//// Observe the identities and catalog traffic of simultaneous and
//// restarted pools on a shared disposable PostgreSQL endpoint.

import dream_errors.{get_cause}
import dream_postgres/codec.{int, text}
import dream_postgres/config.{
  Held, Waiting, set_health_check_interval, set_pool_events, set_pool_size, user,
}
import dream_postgres/pool.{
  create_named_connection, create_pool_child, create_pool_name,
  run_with_connection, start_pool, stop_pool,
}
import dream_postgres/query.{one, query, run_sql}
import dream_postgres/row.{column, row, single}
import driver/proxy.{client_end, start_proxy, stop_proxy, watch_client_end}
import driver/server_connection.{start_in_ended_owner}
import driver/servers.{first_driver_server}
import fixtures/catalog_peer.{read_statement_types}
import fixtures/catalog_race.{type Load, observe_catalogs}
import fixtures/server_pools.{config}
import fixtures/supervisors.{restart_named_pool, stop_supervisor}
import gleam/erlang/process.{new_subject, receive, send, spawn_unlinked}
import gleam/otp/static_supervisor.{OneForOne, add, new, start}
import gleam/result.{flatten, map_error, replace_error, try}
import gleam/string.{inspect}

/// Direct observations from each role, and all catalog loads in order.
pub type Lifetime {
  /// The original and replacement backend identifiers must differ.
  Lifetime(first: String, second: String, distinct: Bool, loads: List(Load))
}

/// Verify the integer description through the application interceptor.
pub fn read_integer(port) {
  use pool <- try(start_pool(settings(port, "dream")) |> map_error(inspect))
  let result = read_statement_types("SELECT 42", pool)
  stop_pool(pool)
  result
}

/// A stopped pool must no longer prepare a request that needs its catalog.
pub fn read_closed(port) {
  use pool <- try(start_pool(settings(port, "dream")) |> map_error(inspect))
  let first = identity(pool)
  stop_pool(pool)
  use _initial <- try(first)
  case one(query("SELECT 42"), single(int), pool) {
    Error(failure) -> Ok(get_cause(failure).reason)
    Ok(_) -> Error("The stopped pool still served an integer query")
  }
}

/// Kill the supervised pool only after the second request has queued.
/// The waiting caller must observe the loss of its original manager.
pub fn read_interrupted_wait() {
  let events = new_subject()
  let settings =
    settings(first_driver_server.port, "dream") |> set_pool_events(events)
  let name = create_pool_name("interrupted_wait")
  use spec <- try(create_pool_child(settings, name:) |> map_error(inspect))
  use supervisor <- try(start_child(spec) |> map_error(inspect))
  let pool = create_named_connection(name)
  let answer =
    run_with_connection(pool, run: interrupt_wait(
      pool,
      events,
      supervisor.pid,
      _,
    ))
  stop_supervisor(supervisor.pid)
  answer |> map_error(inspect) |> flatten
}

/// Read the same type from two pools before either shuts down.
pub fn read_simultaneous() {
  observe_catalogs(check_roles)
}

/// Read the same type through a named handle before and after replacement.
pub fn read_restart() {
  observe_catalogs(check_restart)
}

/// Attempt to register an existing name, then query the original.
pub fn read_duplicate() {
  let settings = settings(first_driver_server.port, "dream")
  let name = create_pool_name("duplicate_child")
  use spec <- try(create_pool_child(settings, name:) |> map_error(inspect))
  use supervisor <- try(start_child(spec) |> map_error(inspect))
  let answer = check_duplicate(name, spec)
  stop_supervisor(supervisor.pid)
  answer
}

/// Require the supervisor to reject a child with no live connections.
pub fn read_invalid_size() {
  let name = create_pool_name("invalid_child")
  let settings = config(first_driver_server.port) |> set_pool_size(0)
  use spec <- try(create_pool_child(settings, name:) |> map_error(inspect))
  check_refusal(spec)
}

/// Reject invalid health intervals before constructing the child.
pub fn read_invalid_interval() {
  let name = create_pool_name("invalid_interval")
  let settings =
    config(first_driver_server.port) |> set_health_check_interval(0)
  case create_pool_child(settings, name:) {
    Error(failure) -> Ok(get_cause(failure).reason)
    Ok(_) -> Error("The invalid health interval reached a child spec")
  }
}

/// Both SQL and an explicit checkout must fail while a name has no child.
pub fn read_absent() {
  let pool = create_named_connection(create_pool_name("absent_child"))
  case
    run_sql("SELECT 1", pool),
    run_with_connection(pool, run: fn(_held) { Nil })
  {
    Error(sql), Error(held) ->
      Ok(#(get_cause(sql).reason, get_cause(held).reason))
    sql, held -> Error("Expected two refusals: " <> inspect(#(sql, held)))
  }
}

/// Wait for the Terminate frame when the owner exits normally.
pub fn read_termination() {
  use #(port, proxy) <- try(start_proxy(first_driver_server.port))
  let result = check_termination(port, proxy)
  stop_proxy(proxy)
  result
}

fn settings(port, role) {
  config(port) |> user(role) |> set_pool_size(1)
}

fn identity(pool) {
  one(query("SELECT current_user::text, pg_backend_pid()"), read_fields(), pool)
  |> map_error(inspect)
}

fn read_fields() {
  use role <- column(text)
  use pid <- column(int)
  row(#(role, pid))
}

fn check_roles(port, loads) {
  use first <- try(start_pool(settings(port, "dream")) |> map_error(inspect))
  let result = compare_roles(first, port, loads)
  stop_pool(first)
  result
}

fn compare_roles(first, port, loads) {
  use second <- try(
    start_pool(settings(port, "dream_trust")) |> map_error(inspect),
  )
  let result = read_roles(first, second, loads)
  stop_pool(second)
  result
}

fn read_roles(first, second, loads) {
  use original <- try(identity(first))
  use other <- try(identity(second))
  use final <- try(identity(first))
  use observed <- try(loads())
  case final == original {
    True -> Ok(Lifetime(original.0, other.0, original.1 != other.1, observed))
    False -> Error("The original backend changed after a query on another pool")
  }
}

fn start_child(spec) {
  new(OneForOne) |> add(spec) |> start
}

fn check_restart(port, loads) {
  let name = create_pool_name("replace_child")
  use spec <- try(
    create_pool_child(settings(port, "dream_trust"), name:)
    |> map_error(inspect),
  )
  use supervisor <- try(start_child(spec) |> map_error(inspect))
  let answer =
    observe_restart(create_named_connection(name), supervisor.pid, loads)
  stop_supervisor(supervisor.pid)
  answer
}

fn observe_restart(pool, supervisor, loads) {
  use first <- try(identity(pool))
  use Nil <- try(restart_named_pool(supervisor))
  use second <- try(identity(pool))
  use observed <- try(loads())
  Ok(Lifetime(first.0, second.0, first.1 != second.1, observed))
}

fn check_duplicate(name, spec) {
  use Nil <- try(check_refusal(spec))
  use pair <- try(identity(create_named_connection(name)))
  Ok(pair.0)
}

fn check_refusal(spec) {
  use answer <- try(start_in_ended_owner(fn() { start_child(spec) }))
  case answer {
    Error(_) -> Ok(Nil)
    Ok(_) -> Error("The supervisor accepted an invalid child")
  }
}

fn interrupt_wait(pool, events, supervisor, held) {
  use _confirmed <- try(identity(held))
  use Nil <- try(wait_for_event(events, Held(0), 12))
  let replies = new_subject()
  spawn_unlinked(fn() { send(replies, run_sql("SELECT 2", pool)) })
  use Nil <- try(wait_for_event(events, Waiting(1), 12))
  use Nil <- try(restart_named_pool(supervisor))
  case receive(replies, 3000) {
    Ok(Error(failure)) -> Ok(get_cause(failure).reason)
    other ->
      Error("The original waiter did not report a failure: " <> inspect(other))
  }
}

fn wait_for_event(events, wanted, remaining) {
  case receive(events, 2000) {
    Ok(event) if event == wanted -> Ok(Nil)
    Ok(_) if remaining > 0 -> wait_for_event(events, wanted, remaining - 1)
    other ->
      Error(
        "Expected " <> inspect(wanted) <> " and received " <> inspect(other),
      )
  }
}

fn check_termination(port, proxy) {
  let started = new_subject()
  spawn_unlinked(fn() { own_session(port, started) })
  use result <- try(
    receive(started, 5000) |> replace_error("The pool owner never answered"),
  )
  use finish <- try(result)
  let watch = watch_client_end(proxy)
  send(finish, Nil)
  Ok(client_end(watch))
}

fn own_session(port, started) {
  let finish = new_subject()
  let answer = query_owned(port, finish)
  send(started, answer)
  case answer {
    Error(_) -> Nil
    Ok(_) -> wait_for_finish(finish, started)
  }
}

fn wait_for_finish(finish, started) {
  case receive(finish, 5000) {
    Ok(Nil) -> Nil
    Error(Nil) ->
      send(
        started,
        Error("Timeout waiting for the caller to release the pool owner"),
      )
  }
}

fn query_owned(port, finish) {
  use pool <- try(start_pool(settings(port, "dream")) |> map_error(inspect))
  use _session <- try(identity(pool))
  Ok(finish)
}
