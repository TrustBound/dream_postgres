//// A fake server that lets a connection log in once, ends the session,
//// and then behaves badly on the reconnect (see
//// `driver_reconnect_server_ffi.erl`), for the tests of the setup
//// deadline on a reconnect.

import dream_errors.{get_cause}
import dream_postgres/config.{
  type PoolEvent, ConnectFailed, Disconnected, set_pool_events, set_pool_size,
  set_reconnect_delays, set_setup_timeout,
}
import dream_postgres/error.{type Reason}
import dream_postgres/pool.{type Connection, start_pool, stop_pool}
import dream_postgres/query.{run_sql}
import dream_test/context.{type Context, setup}
import fixtures/server_pools.{config}
import gleam/erlang/process.{type Pid, type Subject, new_subject, receive}
import gleam/result.{map_error, try}
import gleam/string.{inspect}

/// What the fake server does on the second connection.
pub type SecondConnection {
  /// It sends nothing.
  Silent
  /// It sends `head`, then one byte each `interval_milliseconds`, so the
  /// message never ends.
  Trickle(head: BitArray, interval_milliseconds: Int)
}

/// A running reconnect server.
pub type ReconnectServer

/// A running silent server that tells when it accepted a connection.
pub type SilentServer

/// What a reconnect against the fake server gave.
pub type BadReconnect {
  BadReconnect(
    connection: Connection,
    /// The session loss and the subsequent failure to reconnect.
    events: List(Reason),
    /// The result of attempting a checkout while reconnection was pending.
    waiting_answer: Result(Nil, Reason),
  )
}

/// Starts a server that accepts one connection and never sends a byte,
/// and gives its port.
@external(erlang, "driver_reconnect_server_ffi", "start_silent")
pub fn start_watched_silent_server() -> Result(#(Int, SilentServer), String)

/// Waits until the silent server accepted its connection.
@external(erlang, "driver_reconnect_server_ffi", "wait_for_connection")
pub fn wait_for_connection(server: SilentServer) -> Result(Nil, String)

/// Kills the one process that `pid` links to.
@external(erlang, "driver_reconnect_server_ffi", "kill_linked_process")
pub fn kill_linked_process(pid: Pid) -> Result(Nil, String)

/// The one process that `pid` links to.
@external(erlang, "driver_reconnect_server_ffi", "linked_process")
pub fn linked_process(pid: Pid) -> Result(Pid, String)

/// How many monitors `pid` holds on other processes.
@external(erlang, "driver_reconnect_server_ffi", "monitor_count")
pub fn monitor_count(pid: Pid) -> Result(Int, String)

/// How many monitors other processes hold on `pid`.
@external(erlang, "driver_reconnect_server_ffi", "monitored_by_count")
pub fn monitored_by_count(pid: Pid) -> Result(Int, String)

/// Listens on `port` and passes the bytes of one client to `server_port`
/// on localhost and back.
@external(erlang, "driver_reconnect_server_ffi", "start_forwarder")
pub fn start_forwarder(port: Int, server_port: Int) -> Result(Nil, String)

/// A context setup whose act starts a connection with a setup timeout of
/// `setup_timeout` milliseconds against the fake server, waits until the
/// reconnect is on the second connection, sends a request, and takes the
/// first two events. The teardown stops the connection.
pub fn bad_reconnect_setup(
  second: SecondConnection,
  setup_timeout: Int,
) -> Context(BadReconnect) {
  setup(
    setup: fn() { reconnect_badly(second, setup_timeout) },
    teardown: stop_bad_reconnect,
  )
}

@external(erlang, "driver_reconnect_server_ffi", "start")
fn start_ffi(
  second: SecondConnection,
) -> Result(#(Int, ReconnectServer), String)

@external(erlang, "driver_reconnect_server_ffi", "wait_for_second_connection")
fn wait_for_second_connection(server: ReconnectServer) -> Result(Nil, String)

fn reconnect_badly(
  second: SecondConnection,
  setup_timeout: Int,
) -> Result(BadReconnect, String) {
  use #(port, server) <- try(start_ffi(second))
  let events = new_subject()
  use connection <- try(
    config(port)
    |> set_pool_size(1)
    |> set_setup_timeout(setup_timeout)
    |> set_reconnect_delays(
      first_delay_milliseconds: 25,
      longest_delay_milliseconds: 250,
    )
    |> set_pool_events(events)
    |> start_pool
    |> map_error(inspect),
  )
  watch_reconnect(server, events, connection)
  |> map_error(fn(error) {
    stop_pool(connection)
    error
  })
}

fn watch_reconnect(
  server: ReconnectServer,
  events: Subject(PoolEvent),
  connection: Connection,
) -> Result(BadReconnect, String) {
  use Nil <- try(wait_for_second_connection(server))
  let waiting_answer =
    run_sql("SELECT 1", connection)
    |> map_error(fn(failure) { get_cause(failure).reason })
  use lost <- try(next_failure(events, 12))
  use reconnect_end <- try(next_failure(events, 12))
  Ok(BadReconnect(connection:, events: [lost, reconnect_end], waiting_answer:))
}

fn next_failure(events, remaining) {
  case receive(events, 2000) {
    Ok(Disconnected(0, failure)) | Ok(ConnectFailed(0, failure)) ->
      Ok(get_cause(failure).reason)
    Ok(_) if remaining > 0 -> next_failure(events, remaining - 1)
    other -> Error("Missing pool event: " <> inspect(other))
  }
}

fn stop_bad_reconnect(outcome: BadReconnect) -> Result(Nil, String) {
  stop_pool(outcome.connection)
  Ok(Nil)
}
