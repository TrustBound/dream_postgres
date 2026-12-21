//// Connection and send failures as seen by callers over loopback sockets.

import dream_errors.{get_cause}
import dream_postgres/config.{
  AuthorityFile, CheckAuthorityAndHost, TimeoutAfter, TlsOff, TlsRequired,
  set_pool_size, set_query_timeout, set_setup_timeout,
}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{run_with_connection, start_pool, stop_pool}
import dream_postgres/query.{run_sql}
import dream_postgres/server_text.{describe, start_connection, stop_connection}
import driver/fake_server.{
  CloseTlsAfterQuery, CorruptRecord, ResetAfterQuery, start_fault,
}
import driver/proxy.{answer_next_request, start_proxy, stop_proxy}
import driver/servers.{first_driver_server}
import fixtures/driver_tls.{certificate_authority}
import fixtures/protocol_peer.{observe_connection}
import fixtures/server_pools
import gleam/result.{map_error, try}
import gleam/string.{inspect, repeat}

/// Wait for the client to send its request before interrupting the socket.
pub fn run_interrupted_query(fault, tls) {
  use port <- try(start_fault(fault))
  let settings = server_pools.config(port) |> config.tls(tls)
  use session <- try(
    start_connection(settings, options: "") |> map_error(inspect),
  )
  let response = describe(session, <<"SELECT 1":utf8>>)
  stop_connection(session)
  Ok(response |> map_error(get_reason))
}

/// The peer resets the socket after reading the request.
pub fn read_reset() {
  run_interrupted_query(ResetAfterQuery, TlsOff)
}

/// The peer sends an orderly TLS shutdown after reading the request.
pub fn read_closed_query() {
  run_secure_query(CloseTlsAfterQuery)
}

/// The peer sends a malformed TLS record in place of a response.
pub fn read_invalid_record() {
  run_secure_query(CorruptRecord)
}

/// Queue the startup packet ahead of the password. The peer requests a
/// password but never drains the startup packet. Keep the public send timeout.
pub fn read_blocked_login(open) {
  use port <- try(open(<<"R", 8:32, 3:32>>))
  observe_connection(
    server_pools.config(port) |> set_setup_timeout(12_000),
    repeat("x", 4_000_000),
  )
}

/// Reply to a still pending query with CopyInResponse and stop reading.
/// The client then has to send CopyFail behind the queued query.
pub fn read_blocked_send() {
  use #(port, proxy) <- try(start_proxy(first_driver_server.port))
  let response = run_blocked_send(port, proxy)
  stop_proxy(proxy)
  response
}

fn get_reason(failure: dream_errors.Error(PostgresError)) {
  get_cause(failure).reason
}

fn run_secure_query(behavior) {
  let verify = CheckAuthorityAndHost(AuthorityFile(certificate_authority))
  run_interrupted_query(
    behavior("test/fixtures/ssl/server.crt", "test/fixtures/ssl/server.key"),
    TlsRequired(verify, False),
  )
}

fn run_blocked_send(port, proxy) {
  use pool <- try(
    server_pools.config(port)
    |> set_pool_size(1)
    |> set_query_timeout(TimeoutAfter(12_000))
    |> start_pool
    |> map_error(inspect),
  )
  let response = run_with_connection(pool, run: block_query(proxy, _))
  stop_pool(pool)
  response |> map_error(inspect)
}

fn block_query(proxy, held) {
  answer_next_request(proxy, <<"G", 7:32, 0, 0:16>>)
  run_sql("SELECT '" <> repeat("x", 8_000_000) <> "'", held)
  |> map_error(get_reason)
}
