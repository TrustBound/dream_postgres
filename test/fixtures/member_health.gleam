//// Watch public checkout events and PostgreSQL activity. A proxy can
//// keep a health check on the wire or end the old session during it.

import dream_errors.{get_cause}
import dream_postgres/codec.{bool, int, text}
import dream_postgres/config.{
  type PoolEvent, Disconnected, Free, Held, Reconnected, set_checkout_timeout,
  set_health_check_interval, set_pool_events, set_pool_size,
  set_reconnect_delays,
}
import dream_postgres/error.{
  type Reason, ClosedByServer, ConnectionLost, Reset, Server,
}
import dream_postgres/pool.{run_with_connection, start_pool, stop_pool}
import dream_postgres/query.{one, parameter, query}
import dream_postgres/row.{single}
import dream_postgres/sql_state.{AdminShutdown}
import driver/proxy.{
  client_end, close_client, freeze, next_kept, reset_client, start_proxy,
  stop_proxy, watch_client_end,
}
import driver/servers.{first_driver_server}
import fixtures/now_milliseconds.{now_milliseconds}
import fixtures/server_pools.{config}
import gleam/erlang/process.{new_subject, receive}
import gleam/list.{reverse}
import gleam/result.{flatten, map_error, try}
import gleam/string.{inspect}

/// How an idle session fails during its health check.
pub type Fault {
  /// The original socket remains open and does not forward any bytes.
  Stalled
  /// The original socket closes during the check.
  Closed
}

/// The lifecycle of a replacement seen through the application API.
pub type Replacement {
  /// Ordered events from startup through first use of the replacement.
  Replacement(
    before: List(PoolEvent),
    loss: Reason,
    after: List(PoolEvent),
    changed: Bool,
  )
}

/// Cause of a lost idle session.
pub type IdleLoss {
  /// A network peer closes its side of the socket.
  SocketClosed
  /// A peer resets the socket without an orderly close.
  SocketReset
  /// PostgreSQL terminates the session on a control connection.
  ServerTerminated
}

/// Stop an idle session and wait for the original member to reconnect.
pub fn read_idle_loss(port, loss) {
  use #(local, proxy) <- try(start_proxy(port))
  let events = new_subject()
  let options =
    settings(local) |> set_reconnect_delays(10, 50) |> set_pool_events(events)
  let result = with_pool(options, lose_idle(events, proxy, port, loss, _))
  stop_proxy(proxy)
  result
}

/// Check the idle interval using the server clock and its own activity view.
pub fn read_interval(milliseconds) {
  let options = settings(first_driver_server.port)
  let checked = options |> set_health_check_interval(milliseconds)
  with_pool(checked, read_activity(options, milliseconds, _))
}

/// Observe the real health query and require a fresh backend afterwards.
pub fn read_health_loss(fault) {
  use proxy, options <- with_proxy
  fail_check(fault, proxy, options)
}

/// Stop a live pool and capture the client's final bytes.
pub fn read_shutdown() {
  with_proxy(shutdown)
}

/// Disconnect a held session while the callback is still running.
pub fn read_replacement() {
  with_proxy(disconnect)
}

fn settings(port) {
  config(port)
  |> set_pool_size(1)
  |> set_checkout_timeout(12_000)
  |> set_reconnect_delays(60_000, 60_000)
}

fn with_proxy(run) {
  use #(port, proxy) <- try(start_proxy(first_driver_server.port))
  let answer = run(proxy, settings(port))
  stop_proxy(proxy)
  answer
}

fn with_pool(options, run) {
  use pool <- try(start_pool(options) |> map_error(inspect))
  let result = run(pool)
  stop_pool(pool)
  result
}

fn backend(held) {
  one(query("SELECT pg_backend_pid()"), single(int), held) |> map_error(inspect)
}

fn read_activity(options, milliseconds, pool) {
  use #(id, time) <- try(
    run_with_connection(pool, run: read_clock) |> map_error(inspect) |> flatten,
  )
  let statement =
    query(
      "SELECT CASE WHEN query = 'SELECT 1' AND state = 'idle' THEN (query_start - $1::text::timestamptz >= $2::int * interval '1 millisecond')::text ELSE 'waiting' END FROM pg_stat_activity WHERE pid = $3",
    )
    |> parameter(text, time)
    |> parameter(int, milliseconds)
    |> parameter(int, id)
  with_pool(options, poll(statement, now_milliseconds() + 5000, _))
}

fn read_clock(held) {
  use id <- try(backend(held))
  use time <- try(
    one(query("SELECT clock_timestamp()::text"), single(text), held)
    |> map_error(inspect),
  )
  Ok(#(id, time))
}

fn poll(statement, deadline, control) {
  use status <- try(one(statement, single(text), control) |> map_error(inspect))
  check_activity(status, statement, deadline, control)
}

fn check_activity(status, statement, deadline, control) {
  case status, now_milliseconds() > deadline {
    "waiting", False -> poll(statement, deadline, control)
    "waiting", True -> Error("PostgreSQL did not report an idle SELECT 1")
    value, _ -> Ok(value)
  }
}

fn fail_check(fault, proxy, options) {
  let checked = options |> set_health_check_interval(50)
  with_pool(checked, check_health(proxy, fault, _))
}

fn check_health(proxy, fault, pool) {
  use first <- try(backend(pool))
  let kept = freeze(proxy)
  use bytes <- try(next_kept(kept))
  case fault {
    Stalled -> Nil
    Closed -> close_client(proxy)
  }
  use second <- try(backend(pool))
  Ok(#(bytes, first != second))
}

fn shutdown(proxy, options) {
  use pool <- try(start_pool(options) |> map_error(inspect))
  let first = backend(pool)
  let watch = watch_client_end(proxy)
  stop_pool(pool)
  use _id <- try(first)
  Ok(client_end(watch))
}

fn lose_idle(events, proxy, port, loss, pool) {
  use _start <- try(events_until_free(events, [], 10))
  use first <- try(backend(pool))
  use _released <- try(events_until_free(events, [], 10))
  use Nil <- try(disrupt(loss, proxy, port, first))
  use reason <- try(watch_restart(events))
  use second <- try(backend(pool))
  Ok(#(reason, first != second))
}

fn disrupt(loss, proxy, port, id) {
  case loss {
    SocketReset -> Ok(reset_client(proxy))
    SocketClosed -> Ok(close_client(proxy))
    ServerTerminated -> with_pool(settings(port), end_session(id, _))
  }
}

fn end_session(id, control) {
  let statement =
    query(
      "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE pid = $1 AND datname = current_database() AND usename = current_user AND state = 'idle'",
    )
    |> parameter(int, id)
  use ended <- try(one(statement, single(bool), control) |> map_error(inspect))
  case ended {
    True -> Ok(Nil)
    False -> Error("PostgreSQL did not terminate the idle backend")
  }
}

fn watch_restart(events) {
  case receive(events, 3000), receive(events, 3000) {
    Ok(Disconnected(0, error)), Ok(Reconnected(0)) ->
      read_loss(get_cause(error).reason)
    first, second ->
      Error(
        "Expected a disconnect and reconnect: " <> inspect(#(first, second)),
      )
  }
}

fn read_loss(reason) {
  case reason {
    ConnectionLost(Reset) -> Ok(SocketReset)
    ConnectionLost(ClosedByServer) -> Ok(SocketClosed)
    Server(report) if report.sql_state == AdminShutdown -> Ok(ServerTerminated)
    other -> Error("Unexpected idle failure: " <> inspect(other))
  }
}

fn disconnect(proxy, options) {
  let events = new_subject()
  with_pool(options |> set_pool_events(events), observe(proxy, events, _))
}

fn observe(proxy, events, pool) {
  use initial <- try(events_until_free(events, [], 10))
  use #(first, reason) <- try(
    run_with_connection(pool, run: break_session(proxy, events, _))
    |> map_error(inspect)
    |> flatten,
  )
  use after <- try(events_until_free(events, [], 10))
  use second <- try(backend(pool))
  Ok(Replacement(initial, reason, after, first != second))
}

fn break_session(proxy, events, held) {
  use id <- try(backend(held))
  close_client(proxy)
  case receive(events, 2000), receive(events, 2000) {
    Ok(Held(0)), Ok(Disconnected(0, failure)) ->
      Ok(#(id, get_cause(failure).reason))
    first, second ->
      Error("Expected Held then Disconnected: " <> inspect(#(first, second)))
  }
}

fn events_until_free(events, seen, left) {
  case receive(events, 4000) {
    Ok(Free(0) as event) -> Ok(reverse([event, ..seen]))
    Ok(event) if left > 0 -> events_until_free(events, [event, ..seen], left - 1)
    other -> Error("Expected a free member: " <> inspect(other))
  }
}
