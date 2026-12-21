//// Verify recovery with one database session, a second connection for
//// lock control and a local proxy that can withhold a single rollback.

import dream_postgres/codec.{bool, int}
import dream_postgres/config.{
  Returned, set_pool_events, set_pool_size, set_return_rollback_timeout,
}
import dream_postgres/error.{get_sql_state}
import dream_postgres/pool.{run_with_connection, start_pool, stop_pool}
import dream_postgres/query.{one, query, run_sql}
import dream_postgres/row.{single}
import dream_postgres/sql_state.{NoActiveSqlTransaction}
import driver/proxy.{freeze, next_kept, start_proxy, stop_proxy}
import driver/servers.{first_driver_server}
import fixtures/now_milliseconds.{now_milliseconds}
import fixtures/server_pools.{config}
import gleam/erlang/process.{kill, new_subject, receive, send, spawn_unlinked}
import gleam/int.{to_string}
import gleam/option.{Some}
import gleam/result.{flatten, map_error, replace_error, try}
import gleam/string.{inspect}

/// What happens while the initial checkout has a transaction open.
pub type End {
  /// The caller returns without committing.
  ReturnedNormally
  /// The caller dies after opening a savepoint.
  CallerDied
  /// The caller dies with an in-flight query waiting on a real lock.
  BlockedCallerDied
}

/// What the replacement checkout can actually see.
pub type Recovery {
  /// Compare the server PID and try a transaction-only operation.
  Recovery(same_backend: Bool, outside_transaction: Bool)
}

/// A single checkout opens a savepoint and leaves the transaction open.
/// Only the pool can reset this connection for the next caller.
pub fn read_recovery(port, ending) {
  let events = new_subject()
  let options = settings(port) |> set_pool_events(events)
  with_pool(options, check_recovery(port, events, ending, _))
}

/// Hold back the actual ROLLBACK past the return deadline.
pub fn read_timeout() {
  use #(port, proxy) <- try(start_proxy(first_driver_server.port))
  let options = settings(port) |> set_return_rollback_timeout(50)
  let answer = with_pool(options, stall_rollback(proxy, _))
  stop_proxy(proxy)
  answer
}

fn settings(port) {
  config(port) |> set_pool_size(1)
}

fn with_pool(options, run) {
  use pool <- try(start_pool(options) |> map_error(inspect))
  let result = run(pool)
  stop_pool(pool)
  result
}

fn with_hold(pool, run) {
  run_with_connection(pool, run:) |> map_error(inspect) |> flatten
}

fn backend(held) {
  one(query("SELECT pg_backend_pid()"), single(int), held) |> map_error(inspect)
}

fn begin_session(held) {
  use Nil <- try(
    run_sql("BEGIN; SAVEPOINT active_checkout", held) |> map_error(inspect),
  )
  backend(held)
}

fn check_recovery(port, events, ending, pool) {
  use initial <- try(leave_open(port, events, ending, pool))
  with_hold(pool, check_session(initial, _))
}

fn leave_open(port, events, ending, pool) {
  case ending {
    ReturnedNormally -> with_hold(pool, begin_session)
    CallerDied -> interrupt(pool, events)
    BlockedCallerDied -> with_pool(settings(port), block(pool, events, _))
  }
}

fn check_session(initial, held) {
  use current <- try(backend(held))
  case run_sql("SAVEPOINT after_return", held) {
    Error(failure) -> check_idle(get_sql_state(failure), initial, current)
    Ok(Nil) -> Ok(Recovery(current == initial, False))
  }
}

fn check_idle(code, initial, current) {
  case code {
    Some(NoActiveSqlTransaction) -> Ok(Recovery(current == initial, True))
    other -> Error("Unexpected savepoint failure: " <> inspect(other))
  }
}

fn stall_rollback(proxy, pool) {
  use #(initial, kept) <- try(with_hold(pool, freeze_return(proxy, _)))
  use bytes <- try(next_kept(kept))
  use result <- try(with_hold(pool, check_session(initial, _)))
  Ok(#(bytes, result))
}

fn freeze_return(proxy, held) {
  use initial <- try(begin_session(held))
  Ok(#(initial, freeze(proxy)))
}

fn interrupt(pool, events) {
  let started = new_subject()
  let holder =
    spawn_unlinked(fn() { own_session(pool, started, wait_for_kill) })
  let answer = started_session(started)
  kill(holder)
  use initial <- try(answer)
  use Nil <- try(wait_for_return(events, 12))
  Ok(initial)
}

fn wait_for_kill(_held) {
  let finish = new_subject()
  receive(finish, 10_000) |> replace_error("The checkout was not interrupted")
}

fn block(pool, events, control) {
  with_hold(control, hold_lock(pool, events, _))
}

fn hold_lock(pool, events, control) {
  use key <- try(backend(control))
  let argument = to_string(key) <> ")"
  use Nil <- try(
    run_sql("SELECT pg_advisory_lock(" <> argument, control)
    |> map_error(inspect),
  )
  let result = interrupt_waiter(pool, events, control, key)
  use Nil <- try(unlock(argument, control))
  result
}

fn unlock(argument, control) {
  use released <- try(
    one(query("SELECT pg_advisory_unlock(" <> argument), single(bool), control)
    |> map_error(inspect),
  )
  case released {
    True -> Ok(Nil)
    False -> Error("The control connection no longer owned the lock")
  }
}

fn interrupt_waiter(pool, events, control, key) {
  let started = new_subject()
  let holder =
    spawn_unlinked(fn() { own_session(pool, started, wait_on_lock(key, _)) })
  let answer = wait_until_blocked(started, control)
  kill(holder)
  use initial <- try(answer)
  use Nil <- try(wait_for_return(events, 12))
  Ok(initial)
}

fn own_session(pool, started, run) {
  case with_hold(pool, begin_and_wait(started, run, _)) {
    Error(reason) -> send(started, Error(reason))
    Ok(Nil) -> send(started, Error("The checkout finished before interruption"))
  }
}

fn begin_and_wait(started, run, held) {
  use initial <- try(begin_session(held))
  send(started, Ok(initial))
  run(held)
}

fn started_session(started) {
  receive(started, 5000)
  |> replace_error("No open transaction from the holder")
  |> flatten
}

fn wait_on_lock(key, held) {
  let sql = "SELECT pg_advisory_xact_lock(" <> to_string(key) <> ")"
  run_sql(sql, held) |> map_error(inspect)
}

fn wait_until_blocked(started, control) {
  use initial <- try(started_session(started))
  let sql =
    "SELECT pg_backend_pid() = ANY(pg_blocking_pids("
    <> to_string(initial)
    <> "))"
  use Nil <- try(check_lock(query(sql), control, now_milliseconds() + 5000))
  Ok(initial)
}

fn check_lock(statement, control, deadline) {
  use blocked <- try(
    one(statement, single(bool), control) |> map_error(inspect),
  )
  retry_lock(blocked, statement, control, deadline)
}

fn retry_lock(blocked, statement, control, deadline) {
  case blocked, now_milliseconds() > deadline {
    True, _ -> Ok(Nil)
    False, True -> Error("The server never reported the blocked checkout")
    False, False -> check_lock(statement, control, deadline)
  }
}

fn wait_for_return(events, left) {
  case receive(events, 5000) {
    Ok(Returned(0)) -> Ok(Nil)
    Ok(_) if left > 0 -> wait_for_return(events, left - 1)
    other -> Error("No return after holder exit: " <> inspect(other))
  }
}
