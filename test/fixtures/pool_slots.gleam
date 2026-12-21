//// Check real backend ownership through nested public checkouts. Use
//// the pool's application events as barriers before and after a hold.

import dream_errors.{get_cause}
import dream_postgres/codec.{int, text}
import dream_postgres/config.{
  Connected, Free, Held, Returned, Waiting, password, set_checkout_timeout,
  set_pool_events, set_pool_size, set_reconnect_delays,
} as pool_config
import dream_postgres/error.{ConnectFailed, ConnectionRefused, get_sql_state}
import dream_postgres/pool.{run_with_connection, start_pool, stop_pool}
import dream_postgres/query.{one, query, run_sql}
import dream_postgres/row.{single}
import driver/fake_server.{free_port}
import driver/proxy.{start_proxy, stop_proxy}
import driver/servers.{first_driver_server}
import fixtures/server_pools.{config}
import gleam/erlang/process.{new_subject, receive, send, spawn_unlinked}
import gleam/int.{compare}
import gleam/list.{contains, filter_map, length, sort, unique}
import gleam/result.{flatten, map_error, replace_error, try}
import gleam/string.{inspect}

/// Slots reported while a nested set of queries is active, and afterwards.
pub type Capacity {
  /// The server process identifiers are distinct for simultaneous holds.
  Capacity(
    backends: Int,
    held: List(Int),
    returned: List(Int),
    free: List(Int),
    waiting: Bool,
  )
}

/// Verify the settings used by the server behind a checked-out session.
pub fn read_settings(port) {
  with_pool(config(port) |> set_pool_size(1), verify_settings)
}

/// Capacity observed while holding every backend and after returning them.
pub fn read_capacity(port, size) {
  let events = new_subject()
  with_pool(settings(port, size, events), check_capacity(events, size, _))
}

/// A checkout at capacity times out even though a nested callback still owns each session.
pub fn read_overflow(port, size) {
  let events = new_subject()
  let settings = settings(port, size, events) |> set_checkout_timeout(300)
  with_pool(settings, check_overflow(events, size, _))
}

/// Wait for a queue event and then release its only possible backend.
pub fn read_waiter() {
  let events = new_subject()
  with_pool(settings(first_driver_server.port, 1, events), check_waiter(
    events,
    _,
  ))
}

/// Capture the SQLSTATE provided during authentication.
pub fn read_refusal() {
  let settings =
    config(first_driver_server.port) |> set_pool_size(1) |> password("wrong")
  with_pool(settings, login_with_wrong_password)
}

/// Require a real refusal through a pool of two members.
pub fn read_unavailable() {
  let port = free_port()
  with_pool(settings(port, 2, new_subject()), read_refused(port, _))
}

/// Check both the event and the next checkout after losing the only server.
pub fn read_lost_server() {
  use #(port, proxy) <- try(start_proxy(first_driver_server.port))
  let events = new_subject()
  let settings = settings(port, 1, events) |> set_reconnect_delays(20, 100)
  let answer = with_pool(settings, lose_server(proxy, port, events, _))
  stop_proxy(proxy)
  answer
}

fn settings(port, size, events) {
  config(port) |> set_pool_size(size) |> set_pool_events(events)
}

fn with_pool(settings, run) {
  use pool <- try(start_pool(settings) |> map_error(inspect))
  let answer = run(pool)
  stop_pool(pool)
  answer
}

fn verify_settings(pool) {
  run_with_connection(pool, run: read_identity)
  |> map_error(inspect)
  |> flatten
}

fn read_identity(held) {
  let sql =
    "SELECT current_user || '/' || current_database() || '/' || (current_setting('server_version_num')::int / 10000)::text"
  one(query(sql), single(text), held) |> map_error(inspect)
}

fn backend(pool) {
  one(query("SELECT pg_backend_pid()"), single(int), pool) |> map_error(inspect)
}

fn take(pool, left, ids, run) {
  case left {
    0 -> run(ids)
    _ ->
      run_with_connection(pool, run: hold_next(pool, left, ids, run, _))
      |> map_error(inspect)
      |> flatten
  }
}

fn hold_next(pool, left, ids, run, connection) {
  use id <- try(backend(connection))
  take(pool, left - 1, [id, ..ids], run)
}

fn check_capacity(events, size, pool) {
  use started <- try(collect(events, [], size))
  use #(backends, active) <- try(take(pool, size, [], snapshot(events, _)))
  use released <- try(collect(events, [], size))
  use Nil <- try(check_start(started, size))
  Ok(Capacity(
    backends,
    slots(active, held_slot),
    slots(released, returned_slot),
    slots(released, free_slot),
    contains(active, Waiting(1)),
  ))
}

fn snapshot(events, ids) {
  Ok(#(length(unique(ids)), drain(events, [])))
}

fn check_start(started, size) {
  case length(slots(started, connected_slot)) == size {
    True -> Ok(Nil)
    False -> Error("Missing a connection event: " <> inspect(started))
  }
}

fn slots(messages, read) {
  filter_map(messages, read) |> sort(compare)
}

fn connected_slot(event) {
  case event {
    Connected(slot) -> Ok(slot)
    _ -> Error(Nil)
  }
}

fn free_slot(event) {
  case event {
    Free(slot) -> Ok(slot)
    _ -> Error(Nil)
  }
}

fn held_slot(event) {
  case event {
    Held(slot) -> Ok(slot)
    _ -> Error(Nil)
  }
}

fn returned_slot(event) {
  case event {
    Returned(slot) -> Ok(slot)
    _ -> Error(Nil)
  }
}

fn collect(events, seen, left) {
  case receive(events, 5000), left {
    Ok(Free(_) as event), 1 -> Ok([event, ..seen])
    Ok(Free(_) as event), _ -> collect(events, [event, ..seen], left - 1)
    Ok(event), _ -> collect(events, [event, ..seen], left)
    Error(Nil), _ -> Error("Incomplete event sequence: " <> inspect(seen))
  }
}

fn drain(events, seen) {
  case receive(events, 0) {
    Ok(event) -> drain(events, [event, ..seen])
    Error(Nil) -> seen
  }
}

fn check_overflow(events, size, pool) {
  use _ready <- try(collect(events, [], size))
  take(pool, size, [], overflow(pool, _))
}

fn overflow(pool, ids) {
  case run_sql("SELECT 1", pool) {
    Error(failure) -> Ok(#(length(unique(ids)), get_cause(failure).reason))
    Ok(_) -> Error("More simultaneous holds than configured")
  }
}

fn check_waiter(events, pool) {
  use _ready <- try(collect(events, [], 1))
  let done = new_subject()
  use first <- try(
    run_with_connection(pool, run: start_waiter(events, pool, done, _))
    |> map_error(inspect)
    |> flatten,
  )
  use second <- try(
    receive(done, 5000)
    |> replace_error("No response from the next checkout")
    |> flatten,
  )
  Ok(#(first, second))
}

fn start_waiter(events, pool, done, held) {
  use id <- try(backend(held))
  spawn_unlinked(fn() { send(done, backend(pool)) })
  use Nil <- try(wait_for_checkout(events))
  Ok(id)
}

fn wait_for_checkout(events) {
  case receive(events, 2000) {
    Ok(Waiting(1)) -> Ok(Nil)
    Ok(Held(_)) -> wait_for_checkout(events)
    other -> Error("Expected one queued caller: " <> inspect(other))
  }
}

fn login_with_wrong_password(pool) {
  case run_sql("SELECT 1", pool) {
    Error(failure) -> Ok(get_sql_state(failure))
    Ok(_) -> Error("The wrong password was accepted")
  }
}

fn read_refused(port, pool) {
  case run_sql("SELECT 1", pool) {
    Error(failure) ->
      Ok(#(
        get_cause(failure).reason,
        ConnectFailed(ConnectionRefused("localhost", port)),
      ))
    Ok(_) -> Error("A query ran without a server")
  }
}

fn lose_server(proxy, port, events, pool) {
  use _ready <- try(collect(events, [], 1))
  use _id <- try(backend(pool))
  use _returned <- try(collect(events, [], 1))
  stop_proxy(proxy)
  use failure <- try(read_reconnect(events, 12))
  use #(reason, expected) <- try(read_refused(port, pool))
  Ok(#(failure, reason, expected))
}

fn read_reconnect(events, left) {
  case receive(events, 2000) {
    Ok(pool_config.ConnectFailed(0, failure)) -> Ok(get_cause(failure).reason)
    Ok(_) if left > 0 -> read_reconnect(events, left - 1)
    other -> Error("No failed reconnect: " <> inspect(other))
  }
}
