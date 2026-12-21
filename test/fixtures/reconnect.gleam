//// Observe the full pool event sequence around a network interruption.

import dream_errors.{get_cause}
import dream_postgres/codec.{bool, int}
import dream_postgres/config.{
  Connected, Disconnected, Free, Reconnected, Replacing, Returned, TimeoutAfter,
  set_cancel_timeout, set_pool_events, set_pool_size, set_query_timeout,
  set_reconnect_delays,
}
import dream_postgres/error.{Server}
import dream_postgres/pool.{start_pool, stop_pool}
import dream_postgres/query.{one, query}
import dream_postgres/row.{single}
import dream_postgres/sql_state.{AdminShutdown}
import driver/proxy.{freeze, next_kept, start_proxy, stop_proxy}
import driver/servers.{first_driver_server}
import fixtures/query_frames.{observe_sql}
import fixtures/server_pools
import gleam/erlang/process.{new_subject, receive}
import gleam/list.{reverse}
import gleam/result.{map_error, try}
import gleam/string.{inspect}

/// Read the reason for the session loss before a successful reconnect.
pub fn read_deadline_loss() {
  use events <- try(observe_reconnect(lose_query))
  read_loss(events)
}

/// Run a round trip on the only available session.
pub fn run_checkout(connection) {
  one(query("SELECT 1"), single(int), connection) |> map_error(inspect)
}

/// Capture the failure and reject an unexpected successful result.
pub fn expect_failed_checkout(connection) {
  case run_checkout(connection) {
    Error(reason) -> Ok(reason)
    Ok(number) -> Error("Unexpected query response: " <> inspect(number))
  }
}

/// Wait for the pool to return the session both before and after disruption.
pub fn observe_reconnect(disrupt) {
  use #(endpoint, proxy) <- try(start_proxy(first_driver_server.port))
  let events = new_subject()
  let settings =
    server_pools.config(endpoint)
    |> set_pool_size(1)
    |> set_reconnect_delays(
      first_delay_milliseconds: 10,
      longest_delay_milliseconds: 25,
    )
    |> set_pool_events(events)
    |> set_query_timeout(TimeoutAfter(milliseconds: 200))
    |> set_cancel_timeout(50)
  let outcome = await_reconnect(settings, proxy, events, disrupt)
  stop_proxy(proxy)
  outcome
}

/// Hold the response until the public query and cancellation deadlines expire.
pub fn lose_query(proxy, connection) {
  let frozen = freeze(proxy)
  use failure <- try(expect_failed_checkout(connection))
  use _query <- try(next_kept(frozen))
  Ok(failure)
}

/// Repeat a statement through a new session after an active backend exits.
pub fn read_restart(port, sql) {
  use pool <- after_restart(port)
  one(query(sql), single(int), pool) |> map_error(inspect)
}

/// Inspect the server cache without preparing the inspection query.
pub fn read_prepared(port) {
  use pool <- after_restart(port)
  use Nil <- try(prepare(pool))
  let sql = "SELECT statement FROM pg_prepared_statements ORDER BY statement"
  use results <- try(observe_sql(sql, pool))
  case results {
    [result] -> Ok(result.rows)
    other -> Error("Expected one result, got " <> inspect(other))
  }
}

fn prepare(pool) {
  case one(query("SELECT 42"), single(int), pool) {
    Ok(42) -> Ok(Nil)
    other -> Error("Expected the prepared value, got " <> inspect(other))
  }
}

fn after_restart(port, run) {
  let events = new_subject()
  let config =
    server_pools.config(port)
    |> set_pool_size(1)
    |> set_reconnect_delays(10, 50)
    |> set_pool_events(events)
  use pool <- try(start_pool(config) |> map_error(inspect))
  let result = restart(events, pool, run)
  stop_pool(pool)
  result
}

fn restart(events, pool, run) {
  use Nil <- try(prepare(pool))
  use Nil <- try(end_active(pool))
  use _events <- try(wait_for_reconnect(events, [], 20))
  run(pool)
}

fn end_active(pool) {
  let terminate = query("SELECT pg_terminate_backend(pg_backend_pid())")
  case one(terminate, single(bool), pool) {
    Error(error) -> check_shutdown(get_cause(error).reason)
    Ok(value) -> Error("Unexpected termination response: " <> inspect(value))
  }
}

fn check_shutdown(reason) {
  case reason {
    Server(report) if report.sql_state == AdminShutdown -> Ok(Nil)
    other -> Error("Expected SQLSTATE 57P01, got " <> inspect(other))
  }
}

fn read_loss(events) {
  case events {
    [Disconnected(slot: 0, reason: failure), ..] ->
      Ok(get_cause(failure).reason)
    [_, ..rest] -> read_loss(rest)
    [] -> Error("Expected a disconnect for slot zero")
  }
}

fn await_reconnect(settings, proxy, events, disrupt) {
  use connection <- try(start_pool(settings) |> map_error(inspect))
  let observed = read_reconnected(proxy, events, connection, disrupt)
  stop_pool(connection)
  observed
}

fn read_reconnected(proxy, events, connection, disrupt) {
  use _answer <- try(run_checkout(connection))
  use Nil <- try(wait_for_return(events, False, 20))
  use _stopped <- try(disrupt(proxy, connection))
  use changes <- try(wait_for_reconnect(events, [], 20))
  use _answer <- try(run_checkout(connection))
  Ok(changes)
}

// Returning the result and releasing the session are distinct operations.
// Closing during the rollback would deliberately replace the member.
fn wait_for_return(events, returned, remaining) {
  case receive(events, 2000), returned {
    Ok(Returned(0)), False -> wait_for_return(events, True, remaining - 1)
    Ok(Free(0)), True -> Ok(Nil)
    Ok(_event), _ if remaining > 0 ->
      wait_for_return(events, returned, remaining - 1)
    other, _ ->
      Error(
        "Waiting for the returned session to become free: " <> inspect(other),
      )
  }
}

fn wait_for_reconnect(events, seen, remaining) {
  case receive(events, 2000), seen {
    Ok(Connected(_) as event), [Replacing(_), ..] ->
      Ok(reverse([event, ..seen]))
    Ok(Reconnected(_) as event), _ -> Ok(reverse([event, ..seen]))
    Ok(event), _ if remaining > 0 ->
      wait_for_reconnect(events, [event, ..seen], remaining - 1)
    other, _ -> Error("No reconnect after " <> inspect(#(reverse(seen), other)))
  }
}
