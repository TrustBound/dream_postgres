//// Backend protocol replies sent to a real public client. The caller
//// asserts the typed error as well as the exact phase that rejected it.

import dream_errors.{type Error, get_cause}
import dream_postgres/codec.{field, int}
import dream_postgres/config.{
  AuthorityFile, CacheStatements, CheckAuthority, CheckAuthorityAndHost,
  NoStatementCache, SystemAuthorities, TlsRequired, Waiting, host, notices,
  password, set_checkout_timeout, set_connect_timeout, set_pool_events,
  set_pool_size, set_setup_timeout, tls,
}
import dream_postgres/copy.{run_copy_from}
import dream_postgres/error.{
  type PostgresError, type Reason, ConnectFailed, ConnectionRefused,
}
import dream_postgres/pool.{run_with_connection, start_pool, stop_pool}
import dream_postgres/query.{affected, query, run_sql}
import dream_postgres/raw.{StatementDescription}
import dream_postgres/server_text.{start_connection, stop_connection}
import dream_postgres/table.{table}
import driver/fake_server.{
  Answer, ScramFinal, free_port, start_closing_server, start_fake_server,
  start_silent_server,
}
import driver/proxy.{Closing, CopyReply, Execute, Portal, Prepare, Simple}
import driver/servers.{first_driver_server}
import fixtures/column_description.{new}
import fixtures/query_peer.{
  describe_statement, run_configured, run_script, run_with_cache,
}
import fixtures/server_pools.{config}
import gleam/bit_array.{byte_size}
import gleam/erlang/process.{new_subject, receive, send, spawn}
import gleam/result.{map_error, replace_error, try}
import gleam/string.{inspect, repeat}

const sql = "SELECT 41"

/// A length-prefixed PostgreSQL protocol v3 message.
pub fn frame(tag, body) {
  <<tag, { byte_size(body) + 4 }:32, body:bits>>
}

/// An ordinary server error which must be followed by ReadyForQuery.
pub fn refusal() {
  frame(69, <<"SERROR", 0, "VERROR", 0, "C42601", 0, "Msyntax error", 0, 0>>)
}

/// Return a complete server diagnostic, including the terminating ReadyForQuery.
pub fn shutdown_reply() {
  let failure =
    frame(69, <<
      "SFATAL",
      0,
      "VFATAL",
      0,
      "C57P01",
      0,
      "Mterminating connection due to administrator command",
      0,
      0,
    >>)
  <<failure:bits, "Z", 5:32, "I">>
}

/// An error containing each known field and one unknown field, as sent on the wire.
pub fn duplicate_reply() {
  let failure =
    frame(69, <<
      "SFEHLER",
      0,
      "VERROR",
      0,
      "C23505",
      0,
      "Mduplicate key value violates unique constraint",
      0,
      "DKey (email)=(a@b) already exists.",
      0,
      "Ha hint",
      0,
      "P8",
      0,
      "p3",
      0,
      "qselect 1",
      0,
      "WSQL function",
      0,
      "spublic",
      0,
      "tusers",
      0,
      "cemail",
      0,
      "dtext",
      0,
      "nusers_email_key",
      0,
      "Fnbtinsert.c",
      0,
      "L666",
      0,
      "R_bt_check_unique",
      0,
      "Za field of a newer server",
      0,
      0,
    >>)
  <<failure:bits, "Z", 5:32, "I">>
}

/// A successful statement preceding a later failure in the same batch.
pub fn insert_reply() {
  frame(67, <<"INSERT 0 1", 0>>)
}

/// A COPY TO that a regular query must drain and refuse.
pub fn copy_reply() {
  <<
    "H",
    9:32,
    1,
    1:16,
    1:16,
    "c",
    4:32,
    "C",
    11:32,
    "COPY 0",
    0,
    "Z",
    5:32,
    "I",
  >>
}

/// Submit invalid settings to the same pool constructor as the application.
pub fn config_failure(settings) {
  case start_pool(settings) {
    Error(failure) -> Ok(get_cause(failure).reason)
    Ok(pool) -> {
      stop_pool(pool)
      Error("Invalid settings started a pool")
    }
  }
}

/// Keep an actual session while the client validates the SQL text locally.
pub fn invalid_query() {
  read_failure(run_script([], affected(query("a\u{0000}b"), _)))
}

/// Check the simple query encoder on the same input.
pub fn invalid_sql() {
  read_failure(run_script([], run_sql("a\u{0000}b", _)))
}

/// Observe a refusal before the first COPY chunk.
pub fn copy_failure(bytes) {
  read_failure(
    run_script([description(), CopyReply(bytes)], run_copy_from(
      _,
      into: table("items"),
      columns: ["answer"],
      rows: [1],
      write: fields,
    )),
  )
}

/// Observe a failure during Parse and Describe.
pub fn prepare_failure(bytes) {
  read_failure(run_script([Prepare(bytes)], affected(query(sql), _)))
}

/// Observe a failure during Bind and Execute.
pub fn execute_failure(bytes) {
  read_failure(
    run_script([description(), Execute(bytes)], affected(query(sql), _)),
  )
}

/// Observe a failure while executing simple SQL.
pub fn sql_failure(bytes) {
  read_failure(run_script([Simple(bytes)], run_sql(sql, _)))
}

/// Observe a failure during statement eviction.
pub fn close_failure(bytes) {
  read_failure(
    run_with_cache(CacheStatements(1), [Closing(bytes)], affected(query(sql), _)),
  )
}

/// Observe a failure on a connection without cached statements.
pub fn portal_failure(bytes) {
  read_failure(
    run_with_cache(NoStatementCache, [description(), Portal(bytes)], affected(
      query(sql),
      _,
    )),
  )
}

/// Before authentication even a ParameterStatus or notification is out of order.
pub fn login_failure(bytes) {
  open_session(Answer(bytes), "fixture")
}

/// Simulate a first challenge from a peer with no real credentials.
pub fn challenge_failure(challenge) {
  let data = frame(82, <<11:32, challenge:utf8>>)
  login_failure(<<"R", 23:32, 10:32, "SCRAM-SHA-256", 0, 0, data:bits>>)
}

/// Use a nonce chosen by the client and reject an invalid server final.
pub fn final_failure(message) {
  open_session(ScramFinal(message), "fixture")
}

/// Return the typed refusal when no password is supplied.
pub fn missing_password() {
  open_session(Answer(<<"R", 12:32, 5:32, 1, 2, 3, 4>>), "")
}

/// Exercise the boundary one byte beyond the maximum password length.
pub fn long_password() {
  open_session(Answer(<<"R", 8:32, 3:32>>), repeat("x", 65_531))
}

/// The server replies while the client is still writing a COPY.
pub fn write_failure(bytes) {
  let steps = [
    description(),
    CopyReply(<<"1", 4:32, "2", 4:32, "G", 9:32, 1, 1:16, 1:16, bytes:bits>>),
  ]
  read_failure(
    run_script(steps, run_copy_from(
      _,
      into: table("items"),
      columns: ["answer"],
      rows: [1],
      write: fields,
    )),
  )
}

/// Notices are asynchronous in every query phase. Wait for both the notice
/// and the result of the interrupted statement.
pub fn read_notice() {
  let events = new_subject()
  let notice =
    frame(78, <<"SNOTICE", 0, "VNOTICE", 0, "C00000", 0, "Mprogress", 0, 0>>)
  let reply =
    Execute(<<
      "2",
      4:32,
      notice:bits,
      "C",
      13:32,
      "SELECT 0",
      0,
      "Z",
      5:32,
      "I",
    >>)
  use result <- try(
    run_configured(notices(_, events), [description(), reply], affected(
      query(sql),
      _,
    )),
  )
  use count <- try(map_error(result, inspect))
  use event <- try(
    receive(events, 1000) |> replace_error("No notice delivered"),
  )
  Ok(#(event.message, count))
}

/// Close or reset a TLS request on an ephemeral port and keep that port in the expectation.
pub fn tls_refusal(peer, expected) {
  use #(port, _server) <- try(peer)
  use reason <- try(observe_connection(secure_settings(port), ""))
  Ok(#(reason, ConnectFailed(expected(port))))
}

/// Refuse a plain socket by connecting to a free loopback port.
pub fn refused_connection() {
  let port = free_port()
  use reason <- try(observe_connection(config(port), ""))
  Ok(#(reason, ConnectFailed(ConnectionRefused("localhost", port))))
}

/// Read a TLS answer or certificate before attempting authentication.
pub fn tls_failure(behavior) {
  use #(port, _server) <- try(start_fake_server(behavior))
  observe_connection(secure_settings(port), "")
}

/// Test the setup timeout separately from a timeout during the TLS handshake.
pub fn stalled_login() {
  use port <- try(start_silent_server())
  observe_connection(config(port) |> set_setup_timeout(100), "")
}

/// The server closes after receiving the first eight bytes of a StartupMessage.
pub fn closed_login() {
  use #(port, _server) <- try(start_closing_server())
  observe_connection(config(port), "")
}

/// Check the authority file before completing a real TLS handshake.
pub fn authority_failure(path) {
  let verify = CheckAuthority(AuthorityFile(path))
  observe_connection(
    config(first_driver_server.port) |> tls(TlsRequired(verify, False)),
    "",
  )
}

/// The disposable server is signed by a local CA.
pub fn untrusted_connection() {
  let verify = CheckAuthorityAndHost(SystemAuthorities)
  observe_connection(
    config(first_driver_server.port) |> tls(TlsRequired(verify, False)),
    "",
  )
}

/// Its certificate names localhost but not the numeric loopback address.
pub fn mismatched_host() {
  observe_connection(
    secure_settings(first_driver_server.port) |> host("127.0.0.1"),
    "",
  )
}

/// Keep the typed error from a failed public connection attempt.
pub fn observe_connection(settings, options) {
  case start_connection(settings, options: options) {
    Error(failure) -> Ok(get_cause(failure).reason)
    Ok(session) -> {
      stop_connection(session)
      Error("Expected a failed startup")
    }
  }
}

/// Ask for a second member while holding the only available connection.
pub fn full_checkout() {
  use pool <- try(
    config(first_driver_server.port)
    |> set_pool_size(1)
    |> set_checkout_timeout(300)
    |> start_pool
    |> map_error(inspect),
  )
  let answer =
    run_with_connection(pool, run: fn(_held) { run_sql("SELECT 1", pool) })
    |> map_error(inspect)
  stop_pool(pool)
  read_failure(answer)
}

/// Observe a stalled login from a waiting public checkout.
pub fn failed_checkout() {
  use port <- try(start_silent_server())
  use pool <- try(
    config(port)
    |> set_pool_size(1)
    |> set_setup_timeout(100)
    |> start_pool
    |> map_error(inspect),
  )
  let answer = run_sql("SELECT 1", pool)
  stop_pool(pool)
  read_failure(Ok(answer))
}

/// Request a connection after the pool has finished stopping.
pub fn stopped_checkout() {
  use pool <- try(
    config(first_driver_server.port)
    |> set_pool_size(1)
    |> start_pool
    |> map_error(inspect),
  )
  stop_pool(pool)
  read_failure(Ok(run_sql("SELECT 1", pool)))
}

/// Stop during a pending checkout. A later query would fail before
/// the checkout, when it asks the pool for its settings.
pub fn interrupted_checkout() {
  use port <- try(start_silent_server())
  let events = new_subject()
  let replies = new_subject()
  use pool <- try(
    config(port)
    |> set_pool_size(1)
    |> set_setup_timeout(500)
    |> set_pool_events(events)
    |> start_pool
    |> map_error(inspect),
  )
  let _worker = spawn(fn() { send(replies, run_sql("SELECT 1", pool)) })
  let waiting = wait_for_checkout(events, 10)
  stop_pool(pool)
  use Nil <- try(waiting)
  read_failure(
    receive(replies, 5000)
    |> replace_error("The waiting caller received no answer"),
  )
}

fn wait_for_checkout(events, attempts) {
  case receive(events, 2000) {
    Ok(Waiting(1)) -> Ok(Nil)
    Ok(_) if attempts > 0 -> wait_for_checkout(events, attempts - 1)
    other -> Error("No checkout waited: " <> inspect(other))
  }
}

fn secure_settings(port) {
  let verify = CheckAuthorityAndHost(AuthorityFile("test/fixtures/ssl/ca.crt"))
  config(port) |> tls(TlsRequired(verify, False)) |> set_connect_timeout(1000)
}

fn fields(value) {
  [field(int, value)]
}

fn description() {
  describe_statement(
    StatementDescription(parameters: [], columns: [new("answer", 23)]),
  )
}

fn read_failure(
  observation: Result(Result(a, Error(PostgresError)), String),
) -> Result(Reason, String) {
  use answer <- try(observation)
  case answer {
    Error(failure) -> Ok(get_cause(failure).reason)
    Ok(_) -> Error("Expected the server response to fail the operation")
  }
}

fn open_session(behavior, secret) {
  use #(port, _peer) <- try(start_fake_server(behavior))
  observe_connection(config(port) |> password(secret), "")
}
