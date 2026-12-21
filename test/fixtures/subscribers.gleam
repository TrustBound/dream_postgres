//// Real notice and event subscribers on disposable application pools.

import dream_postgres/codec.{int}
import dream_postgres/config.{
  type PoolEvent, Connected, Free, Reconnected, Replacing, Returned, notices,
  set_pool_events, set_pool_size, set_reconnect_delays,
  set_return_rollback_timeout,
}
import dream_postgres/pool.{run_with_connection, start_pool, stop_pool}
import dream_postgres/query.{one, query, run_sql}
import dream_postgres/row.{single}
import dream_postgres/sql_state.{sql_state_to_string}
import driver/proxy.{close_client, freeze, next_kept, start_proxy, stop_proxy}
import driver/servers.{first_driver_server}
import fixtures/server_pools.{config}
import gleam/erlang/process.{
  named_subject, new_name, new_subject, receive, register, self, unregister,
}
import gleam/list.{reverse}
import gleam/result.{flatten, map_error, replace_error, try}
import gleam/string.{inspect}

/// Public results before and after a message delivery.
pub type Signals {
  /// The notice and pool events of a completed query.
  Signals(
    same_backend: Bool,
    code: String,
    message: String,
    events: List(PoolEvent),
  )
}

/// Public results when the registration changes owner.
pub type Replacement {
  /// Both the original and new backend completed a query.
  Replacement(
    different: Bool,
    before: Bool,
    after: Bool,
    retried: Bool,
    events: List(PoolEvent),
  )
}

const warning = "DO $$ BEGIN RAISE WARNING 'through a sink'; END $$"

/// A named receiver has no registered owner when the first notice arrives.
pub fn warn_without_receiver() {
  let missing = named_subject(new_name("absent_notice_subscriber"))
  with_pool(settings(1) |> notices(missing), check_notice)
}

/// Read pool events and a SQL warning using two independent recipients.
pub fn read_signals() {
  let events = new_subject()
  read_with_events(events)
}

/// An unavailable event recipient cannot prevent delivery of notices.
pub fn read_without_events() {
  let name = new_name("absent_event_subscriber")
  read_with_events(named_subject(name))
}

/// Pool event delivery stays disabled when the name reappears.
pub fn read_later_events() {
  let name = new_name("lost_pool_subscriber")
  let events = named_subject(name)
  let settings = settings(1) |> set_pool_events(events)
  use pool <- try(start_pool(settings) |> map_error(inspect))
  let outcome = check_again(pool, name)
  stop_pool(pool)
  use Nil <- try(outcome)
  Ok(drain(events, []))
}

/// Register a previously unavailable destination and check a second member.
pub fn read_after_failure() {
  let name = new_name("missing_notice_subscriber")
  let events = new_subject()
  let settings =
    settings(2) |> notices(named_subject(name)) |> set_pool_events(events)
  use result <- try(with_pool(settings, run_members(name, _)))
  Ok(Replacement(..result, events: drain(events, [])))
}

/// Reconnect through a loopback proxy after losing a named notice recipient.
pub fn read_after_reconnect() {
  with_proxy(close_session)
}

/// Stall the rollback on check-in so the pool must replace the session.
pub fn read_after_replacement() {
  with_proxy(delay_rollback)
}

fn check_again(pool, name) {
  use _first <- try(backend(pool))
  use Nil <- try(
    register(self(), name) |> replace_error("Cannot restore event receiver"),
  )
  let second = backend(pool)
  use Nil <- try(
    unregister(name) |> replace_error("Cannot unregister event receiver"),
  )
  use _second <- try(second)
  Ok(Nil)
}

fn close_session(proxy, _pool) {
  close_client(proxy)
  Ok(Nil)
}

fn delay_rollback(proxy, pool) {
  use frozen <- try(
    run_with_connection(pool, run: start_transaction(proxy, _))
    |> map_error(inspect)
    |> flatten,
  )
  use _rollback <- try(next_kept(frozen))
  Ok(Nil)
}

fn start_transaction(proxy, held) {
  use Nil <- try(run_sql("BEGIN", held) |> map_error(inspect))
  Ok(freeze(proxy))
}

fn with_proxy(disrupt) {
  use #(port, proxy) <- try(start_proxy(first_driver_server.port))
  let name = new_name("lost_notice_subscriber")
  let events = new_subject()
  let settings =
    config(port)
    |> set_pool_size(1)
    |> set_reconnect_delays(10, 25)
    |> set_return_rollback_timeout(500)
    |> notices(named_subject(name))
    |> set_pool_events(events)
  let result = with_pool(settings, reconnect(disrupt, proxy, name, events, _))
  stop_proxy(proxy)
  result
}

fn read_with_events(events) {
  let warnings = new_subject()
  let settings = settings(1) |> notices(warnings) |> set_pool_events(events)
  use #(before, after) <- try(with_pool(settings, check_notice))
  use warning <- try(
    receive(warnings, 2000) |> replace_error("No PostgreSQL notice"),
  )
  Ok(Signals(
    before == after,
    sql_state_to_string(warning.sql_state),
    warning.message,
    drain(events, []),
  ))
}

fn drain(subject, seen) {
  case receive(subject, 0) {
    Ok(event) -> drain(subject, [event, ..seen])
    Error(Nil) -> reverse(seen)
  }
}

fn run_members(name, pool) {
  run_with_connection(pool, run: warn_other(name, pool, _))
  |> map_error(inspect)
  |> flatten
}

fn warn_other(name, pool, held) {
  use first <- try(send_warning(held))
  use Nil <- try(
    register(self(), name) |> replace_error("Cannot register notice receiver"),
  )
  let result = check_notice(pool)
  let later = send_warning(held)
  let delivered = drain(named_subject(name), [])
  use Nil <- try(
    unregister(name) |> replace_error("Cannot unregister notice receiver"),
  )
  use second <- try(result)
  use third <- try(later)
  Ok(
    Replacement(
      first.0 != second.0,
      first.0 == first.1 && third == first,
      second.0 == second.1,
      delivered != [],
      [],
    ),
  )
}

fn reconnect(disrupt, proxy, name, events, pool) {
  use first <- try(check_notice(pool))
  use Nil <- try(wait_for_return(events, False, 20))
  use Nil <- try(disrupt(proxy, pool))
  use changes <- try(wait_for_connection(events, [], 20))
  use Nil <- try(
    register(self(), name)
    |> replace_error("Cannot register notice receiver after reconnect"),
  )
  let later = check_notice(pool)
  let delivered = drain(named_subject(name), [])
  use Nil <- try(
    unregister(name)
    |> replace_error("Cannot unregister notice receiver after reconnect"),
  )
  use second <- try(later)
  Ok(Replacement(
    first.0 != second.0,
    first.0 == first.1,
    second.0 == second.1,
    delivered != [],
    changes,
  ))
}

fn wait_for_return(events, returned, remaining) {
  case receive(events, 2000), returned {
    Ok(Returned(0)), False -> wait_for_return(events, True, remaining - 1)
    Ok(Free(0)), True -> Ok(Nil)
    Ok(_event), _ if remaining > 0 ->
      wait_for_return(events, returned, remaining - 1)
    other, _ -> Error("No free member after the notice: " <> inspect(other))
  }
}

fn wait_for_connection(events, seen, remaining) {
  case receive(events, 2000), seen {
    Ok(Connected(_) as event), [Replacing(_), ..] ->
      Ok(reverse([event, ..seen]))
    Ok(Reconnected(_) as event), _ -> Ok(reverse([event, ..seen]))
    Ok(event), _ if remaining > 0 ->
      wait_for_connection(events, [event, ..seen], remaining - 1)
    other, _ ->
      Error(
        "No reconnect after losing the notice subscriber: " <> inspect(other),
      )
  }
}

fn settings(size) {
  config(first_driver_server.port) |> set_pool_size(size)
}

fn with_pool(settings, run) {
  use pool <- try(start_pool(settings) |> map_error(inspect))
  let result = run(pool)
  stop_pool(pool)
  result
}

fn check_notice(pool) {
  run_with_connection(pool, run: send_warning)
  |> map_error(inspect)
  |> flatten
}

fn send_warning(held) {
  use before <- try(backend(held))
  use Nil <- try(run_sql(warning, held) |> map_error(inspect))
  use after <- try(backend(held))
  Ok(#(before, after))
}

fn backend(held) {
  one(query("SELECT pg_backend_pid()"), single(int), held) |> map_error(inspect)
}
