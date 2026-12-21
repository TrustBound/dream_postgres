//// Replace a named live pool during a checkout. Only a fresh call
//// may use the new database role or replay a recording.

import dream_errors.{get_cause}
import dream_postgres/codec.{text}
import dream_postgres/config.{
  Free, Returned, record, set_pool_events, set_pool_size, user,
}
import dream_postgres/pool.{
  create_named_connection, create_pool_child, create_pool_name,
  run_with_connection, stop_pool,
}
import dream_postgres/query.{one, query, run_sql}
import dream_postgres/row.{single}
import driver/fake_server.{free_port}
import driver/servers.{first_driver_server}
import fixtures/no_database.{start_empty_recorder}
import fixtures/server_pools.{config}
import fixtures/supervisors.{stop_supervisor}
import gleam/erlang/process.{type Pid, is_alive, new_subject, receive}
import gleam/otp/static_supervisor.{OneForOne, add, new, start}
import gleam/result.{map_error, try}
import gleam/string.{inspect}

/// Start the same public checkout that works on a live pool. Pause while
/// the app switches modes and check both the pending and the next request.
pub fn read_switch() {
  let name = create_pool_name("switch_pool")
  let events = new_subject()
  let live = config(first_driver_server.port) |> set_pool_size(1)
  use root <- try(start_child(live |> set_pool_events(events), name))
  let pool = create_named_connection(name)
  let answer = read_change(root, pool, name, events)
  stop_original(root)
  answer
}

/// The application replaces a child under the same name but with a
/// different PostgreSQL role. A caller that already selected the old
/// settings must not run a statement on the replacement.
pub fn read_role_switch() {
  let name = create_pool_name("switch_role")
  let events = new_subject()
  let original = config(first_driver_server.port) |> set_pool_size(1)
  use root <- try(start_child(original |> set_pool_events(events), name))
  let pool = create_named_connection(name)
  let answer =
    change_role(root, pool, name, events, original |> user("dream_trust"))
  stop_original(root)
  answer
}

fn stop_original(root) {
  case is_alive(root) {
    True -> stop_supervisor(root)
    False -> Nil
  }
}

fn wait_for_idle(events) {
  use Nil <- try(wait_for_event(events, Returned(0), 12))
  wait_for_event(events, Free(0), 12)
}

fn wait_for_event(events, wanted, left) {
  case receive(events, 2000) {
    Ok(event) if event == wanted -> Ok(Nil)
    Ok(_) if left > 0 -> wait_for_event(events, wanted, left - 1)
    other -> Error("Expected " <> inspect(wanted) <> ", got " <> inspect(other))
  }
}

fn change_role(root, pool, name, events, replacement) {
  use original <- try(read_role(pool))
  use Nil <- try(wait_for_idle(events))
  use #(pending, replaced) <- try(
    swap(root, fn() { checkout_role(pool) }, fn() {
      change_pool(root, replacement, name)
    }),
  )
  use current <- try(replaced)
  let result = read_role(pool)
  stop_supervisor(current)
  use after <- try(result)
  use previous <- try(pending)
  Ok(#(original, previous, after))
}

fn read_role(pool) {
  one(query("SELECT current_user::text"), single(text), pool)
  |> map_error(inspect)
}

fn checkout_role(pool) {
  case run_with_connection(pool, run: read_role) {
    Error(failure) -> Error(get_cause(failure).reason)
    Ok(role) -> Ok(role)
  }
}

fn start_child(settings, name) {
  use spec <- try(create_pool_child(settings, name:) |> map_error(inspect))
  use supervisor <- try(
    new(OneForOne) |> add(spec) |> start |> map_error(inspect),
  )
  Ok(supervisor.pid)
}

fn read_change(root, pool, name, events) {
  use Nil <- try(run_sql("SELECT 1", pool) |> map_error(inspect))
  use Nil <- try(wait_for_idle(events))
  use recorder <- try(start_empty_recorder())
  let replacement = config(free_port()) |> record(recorder)
  use #(checkout, replaced) <- try(
    swap(root, fn() { request(pool) }, fn() {
      change_pool(root, replacement, name)
    }),
  )
  use current <- try(replaced)
  let answer = try(checkout, confirm(_, pool))
  stop_pool(pool)
  stop_supervisor(current)
  answer
}

fn request(pool) {
  case run_with_connection(pool, run: fn(_held) { Nil }) {
    Ok(Nil) -> Error("The pending live checkout entered a different pool")
    Error(failure) -> Ok(get_cause(failure).reason)
  }
}

fn change_pool(root, settings, name) {
  stop_supervisor(root)
  start_child(settings, name)
}

fn confirm(checkout, pool) {
  use initial <- try(checkout)
  case run_sql("SELECT 1", pool) {
    Ok(_) -> Error("The replacement unexpectedly ran a real query")
    Error(failure) -> Ok(#(initial, get_cause(failure).reason))
  }
}

@external(erlang, "pool_fault_ffi", "swap")
fn swap(
  root: Pid,
  call: fn() -> a,
  replace: fn() -> Result(Pid, String),
) -> Result(#(Result(a, String), Result(Pid, String)), String)
