//// Session failures between public operations. The loopback peer talks
//// protocol v3, and only the test's own supervised session is stopped.

import dream_errors.{type Error, get_cause}
import dream_postgres/codec.{custom, field, int}
import dream_postgres/config.{
  NoStatementCache, TimeoutAfter, set_query_timeout, set_reconnect_delays,
  set_reconnect_strategy, set_statement_cache,
}
import dream_postgres/copy.{run_copy_from}
import dream_postgres/error.{type PostgresError, Server}
import dream_postgres/query.{one, parameter, query, run_sql}
import dream_postgres/raw.{StatementDescription}
import dream_postgres/row.{single}
import dream_postgres/server_text.{describe, start_connection, stop_connection}
import dream_postgres/sql_state.{sql_state_to_string}
import dream_postgres/table.{table}
import driver/fake_server.{Answer, start_fake_server}
import driver/proxy.{
  ClosePrepare, close_client, freeze, inject, next_kept, start_proxy, stop_proxy,
}
import driver/server_connection.{caller_answer, start_caller}
import driver/servers.{first_driver_server}
import fixtures/backoff_strategies.{capped_delay}
import fixtures/column_description.{new}
import fixtures/pool_faults.{run_observed_session}
import fixtures/protocol_peer.{frame}
import fixtures/query_peer.{encode_description, run_with_cache}
import fixtures/server_pools.{config}
import gleam/erlang/process.{type Pid, sleep}
import gleam/int.{parse, to_string}
import gleam/result.{map_error, replace_error, try}
import gleam/string.{inspect}

/// Observe the socket close before sending a query. Racing the peer's
/// FIN with a new write can turn this into a reset instead of a close.
pub fn read_closed(port, mode) {
  use #(local, proxy) <- try(start_proxy(port))
  let options =
    config(local)
    |> set_statement_cache(mode)
    |> set_retry_delay
  let result =
    run_observed_session(options, fn(held, session) {
      query_after_close(held, session, proxy)
    })
  stop_proxy(proxy)
  result
}

/// Close only after the client has sent the entire Prepare request.
/// The read must fail with the peer closure, even without a named cache.
pub fn read_prepare_loss(mode) {
  use result <- try(
    run_with_cache(mode, [ClosePrepare(mode != NoStatementCache)], one(
      query("SELECT 42::int4"),
      single(int),
      _,
    )),
  )
  read_fault(result)
}

/// A server can omit BackendKeyData. No other session may be cancelled.
pub fn read_keyless() {
  let welcome = <<"R", 8:32, 0:32, "Z", 5:32, "I">>
  use #(port, _) <- try(start_fake_server(Answer(welcome)))
  let options =
    config(port)
    |> set_query_timeout(TimeoutAfter(200))
    |> set_retry_delay
  use session <- try(
    start_connection(options, options: "") |> map_error(inspect),
  )
  let first = read_fault(describe(session, <<"SELECT 1">>))
  let second = read_fault(describe(session, <<"SELECT 2">>))
  stop_connection(session)
  use deadline <- try(first)
  use loss <- try(second)
  Ok(#(deadline, loss))
}

/// PostgreSQL can report a setting between requests. Receiving it must
/// leave the connection ready for a subsequent query.
pub fn read_idle_setting() {
  use held, session, proxy <- run_proxy
  let _paused = suspend_session(session)
  inject(proxy, frame(83, <<"TimeZone", 0, "UTC", 0>>))
  let arrival = wait_for_mail(session, 1, 1_000_000)
  let _running = resume_session(session)
  use Nil <- try(arrival)
  one(query("SELECT 42::int"), single(int), held) |> map_error(inspect)
}

/// A server-side execution error on the unnamed statement keeps its SQLSTATE.
pub fn read_unnamed_error() {
  let options =
    config(first_driver_server.port) |> set_statement_cache(NoStatementCache)
  use held, _ <- run_observed_session(options, _)
  use failure <- try(read_fault(one(query("SELECT 1/0"), single(int), held)))
  case failure {
    Server(report) -> Ok(sql_state_to_string(report.sql_state))
    other -> Error(inspect(other))
  }
}

/// Stop a session only after the peer sees the type lookup, when the
/// original statement has already been described by the server.
pub fn read_catalog_exit() {
  use held, session, proxy <- run_proxy
  let traffic = freeze(proxy)
  let caller =
    start_caller(fn() {
      one(query("SELECT 'a'::custom_type"), single(int), held)
    })
  use _parse <- try(next_kept(traffic))
  let fields = StatementDescription([], [new("value", 90_000)])
  inject(proxy, encode_description(fields))
  use bytes <- try(next_kept(traffic))
  case bytes {
    <<"P", _:bytes>> -> {
      stop_session(session)
      use reply <- try(caller_answer(caller))
      read_fault(reply)
    }
    _ -> Error("Expected the catalog Parse")
  }
}

/// A parameter is encoded after Prepare. Lose the established connection
/// at that boundary, before the application can send Bind.
pub fn read_bind_loss(stopped) {
  use held, session, proxy <- run_proxy
  let codec =
    custom(
      type_name: "int4",
      to_text: encode_after_loss(session, proxy, stopped, _),
      from_text: read_integer,
      placeholder: 0,
    )
  let request = query("SELECT $1::int4") |> parameter(codec, 17)
  read_fault(one(request, single(int), held))
}

/// COPY validates the first row after describing the target but before
/// starting to write. Interrupt exactly that transition.
pub fn read_start_loss(stopped) {
  use held, session, proxy <- run_proxy
  use Nil <- try(
    run_sql("CREATE TEMP TABLE target (n integer)", held) |> map_error(inspect),
  )
  read_fault(
    run_copy_from(
      held,
      into: table("target"),
      columns: ["n"],
      rows: [1],
      write: write_after_loss(session, proxy, stopped, _),
    ),
  )
}

fn query_after_close(held, session, proxy) {
  let _paused = suspend_session(session)
  close_client(proxy)
  let closed = wait_for_close(session, ["tcp_closed"], 1_000_000)
  let _running = resume_session(session)
  use Nil <- try(closed)
  read_fault(one(query("SELECT 42"), single(int), held))
}

fn read_fault(result: Result(a, Error(PostgresError))) {
  case result {
    Error(error) -> Ok(get_cause(error).reason)
    Ok(_) -> Error("Expected an interrupted operation")
  }
}

// These tests observe the first loss on the original checkout. A random
// zero delay would allow a replacement socket to answer a later query.
fn set_retry_delay(options) {
  options
  |> set_reconnect_delays(5000, 5000)
  |> set_reconnect_strategy(capped_delay)
}

fn run_proxy(run) {
  use #(port, proxy) <- try(start_proxy(first_driver_server.port))
  let options = config(port) |> set_retry_delay
  let result =
    run_observed_session(options, fn(held, session) {
      run(held, session, proxy)
    })
  stop_proxy(proxy)
  result
}

fn read_integer(value) {
  parse(value) |> replace_error("Expected an integer")
}

fn encode_after_loss(session, proxy, stopped, value) {
  interrupt(session, proxy, stopped)
  to_string(value)
}

fn write_after_loss(session, proxy, stopped, value) {
  interrupt(session, proxy, stopped)
  [field(int, value)]
}

fn interrupt(session, proxy, stopped) {
  case stopped {
    True -> stop_session(session)
    False -> {
      close_client(proxy)
      sleep(50)
      let _sent = send_unrelated(session, <<"unrelated">>)
      Nil
    }
  }
}

@external(erlang, "driver_copy_test_ffi", "wait_for_message")
fn wait_for_close(
  pid: Pid,
  tags: List(String),
  attempts: Int,
) -> Result(Nil, String)

@external(erlang, "erlang", "suspend_process")
fn suspend_session(pid: Pid) -> Bool

@external(erlang, "erlang", "resume_process")
fn resume_session(pid: Pid) -> Bool

@external(erlang, "driver_copy_test_ffi", "wait_for_mailbox_length")
fn wait_for_mail(pid: Pid, count: Int, attempts: Int) -> Result(Nil, String)

@external(erlang, "driver_listener_test_ffi", "stop_connection_process")
fn stop_session(pid: Pid) -> Nil

@external(erlang, "erlang", "send")
fn send_unrelated(pid: Pid, bytes: BitArray) -> BitArray
