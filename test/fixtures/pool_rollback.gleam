//// Verify recovery with one database session, a second connection for
//// lock control and a local proxy that can withhold a single rollback.

import dream_errors.{type Error, get_cause}
import dream_postgres/codec.{bool, int}
import dream_postgres/config.{
  Connected, Free, Held, Refused, Returned, Stopping, TimeoutAfter, Waiting,
  set_checkout_timeout, set_pool_events, set_pool_size, set_query_timeout,
  set_return_rollback_timeout,
}
import dream_postgres/error.{type PostgresError, type Reason, get_sql_state}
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
  /// The caller catches a raised error without exiting.
  CaughtError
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

/// When to release the advisory lock that prevents a query finishing.
pub type Release {
  /// Release while the pool is draining, before its deadline.
  BeforeDeadline
  /// Release after the pool has closed the session.
  AfterDeadline
}

/// The outcome of a checkout that was waiting for the control session.
pub type Drain {
  /// The running query result, a checkout during drain and one after the stop.
  Drain(running: Result(Nil, Reason), during: Reason, after: Reason)
}

/// Wait for a real lock conflict before asking the pool to drain.
pub fn read_drain(release) {
  let port = first_driver_server.port
  let events = new_subject()
  let options =
    settings(port)
    |> set_query_timeout(TimeoutAfter(20_000))
    |> set_pool_events(events)
  with_pool(options, drain_with_control(port, release, events, _))
}

/// Observe each event and refusal when a waiter times out before a stop.
pub fn read_stop_events() {
  let events = new_subject()
  let options =
    settings(first_driver_server.port)
    |> set_pool_events(events)
    |> set_checkout_timeout(150)
  with_pool(options, walk_events(events, _))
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

@external(erlang, "pool_fault_ffi", "raise_checkout_error")
fn raise_checkout_error(backend: Int) -> Result(Int, String)

@external(erlang, "pool_fault_ffi", "catch_checkout_error")
fn catch_checkout_error(run: fn() -> Result(Int, String)) -> Result(Int, String)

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
    CaughtError -> recover_from_checkout_error(pool, events)
    CallerDied -> interrupt(pool, events)
    BlockedCallerDied -> with_pool(settings(port), block(pool, events, _))
  }
}

// The same process has to survive the error and acquire the only slot again.
// A monitor for a dead caller cannot return this lease.
fn recover_from_checkout_error(pool, events) {
  use Nil <- try(expect(events, Connected(0)))
  use Nil <- try(expect(events, Free(0)))
  use initial <- try(
    catch_checkout_error(fn() { with_hold(pool, raise_in_session) }),
  )
  use Nil <- try(expect(events, Held(0)))
  use Nil <- try(expect(events, Returned(0)))
  Ok(initial)
}

fn raise_in_session(held) {
  use initial <- try(begin_session(held))
  raise_checkout_error(initial)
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

fn drain_with_control(port, release, events, pool) {
  with_pool(settings(port), check_drain(pool, release, events, _))
}

fn check_drain(pool, release, events, control) {
  with_hold(control, stop_while_locked(pool, release, events, _))
}

fn stop_while_locked(pool, release, events, control) {
  use key <- try(backend(control))
  let argument = to_string(key) <> ")"
  use Nil <- try(
    run_sql("SELECT pg_advisory_lock(" <> argument, control)
    |> map_error(inspect),
  )
  let started = new_subject()
  let replies = new_subject()
  spawn_unlinked(fn() {
    send(replies, with_hold(pool, run_blocked(started, key, _)))
  })
  use _blocked <- try(wait_until_blocked(started, control))
  let stopped = new_subject()
  spawn_unlinked(fn() { send(stopped, stop_pool(pool)) })
  use Nil <- try(wait_for_stop(events, 12))
  use during <- try(refused(pool))
  use running <- try(finish_drain(release, control, argument, replies))
  use Nil <- try(
    receive(stopped, 7000) |> replace_error("Pool did not finish draining"),
  )
  use after <- try(refused(pool))
  Ok(Drain(running, during, after))
}

fn run_blocked(started, key, held) {
  use id <- try(backend(held))
  send(started, Ok(id))
  let sql = "SELECT pg_advisory_xact_lock(" <> to_string(key) <> ")"
  Ok(run_sql(sql, held) |> map_error(reason))
}

fn reason(failure: Error(PostgresError)) {
  get_cause(failure).reason
}

fn wait_for_stop(events, left) {
  case receive(events, 2000) {
    Ok(Stopping) -> Ok(Nil)
    Ok(_) if left > 0 -> wait_for_stop(events, left - 1)
    other -> Error("Expected the drain event: " <> inspect(other))
  }
}

fn finish_drain(release, control, argument, replies) {
  case release {
    BeforeDeadline -> {
      use Nil <- try(unlock(argument, control))
      running_result(replies)
    }
    AfterDeadline -> {
      let result = running_result(replies)
      use Nil <- try(unlock(argument, control))
      result
    }
  }
}

fn running_result(replies) {
  receive(replies, 10_000)
  |> replace_error("The running query never returned")
  |> flatten
}

fn refused(pool) {
  case run_sql("SELECT 1", pool) {
    Error(failure) -> Ok(reason(failure))
    Ok(Nil) -> Error("An unavailable pool accepted another checkout")
  }
}

fn walk_events(events, pool) {
  use Nil <- try(expect(events, Connected(0)))
  use Nil <- try(expect(events, Free(0)))
  let done = new_subject()
  use result <- try(with_hold(pool, stop_inside(events, done, pool, _)))
  use Nil <- try(expect(events, Returned(0)))
  use Nil <- try(
    receive(done, 5000) |> replace_error("No stop after the final return"),
  )
  Ok(result)
}

fn stop_inside(events, done, pool, held) {
  use id <- try(backend(held))
  use Nil <- try(expect(events, Held(0)))
  use first <- try(refused(pool))
  use Nil <- try(expect(events, Waiting(1)))
  use Nil <- try(check_refusal(events, first))
  spawn_unlinked(fn() { send(done, stop_pool(pool)) })
  use Nil <- try(expect(events, Stopping))
  use second <- try(refused(pool))
  use Nil <- try(check_refusal(events, second))
  use current <- try(backend(held))
  Ok(#(first, second, id == current))
}

fn expect(events, wanted) {
  case receive(events, 3000) {
    Ok(event) if event == wanted -> Ok(Nil)
    other ->
      Error(
        "Expected " <> inspect(wanted) <> " but received " <> inspect(other),
      )
  }
}

fn check_refusal(events, wanted) {
  case receive(events, 3000) {
    Ok(Refused(failure)) -> compare_failure(reason(failure), wanted)
    other -> Error("Expected a refusal event: " <> inspect(other))
  }
}

fn compare_failure(actual, wanted) {
  case actual == wanted {
    True -> Ok(Nil)
    False ->
      Error("Caller and subscriber disagree: " <> inspect(#(wanted, actual)))
  }
}

fn wait_for_return(events, left) {
  case receive(events, 5000) {
    Ok(Returned(0)) -> Ok(Nil)
    Ok(_) if left > 0 -> wait_for_return(events, left - 1)
    other -> Error("No return after holder exit: " <> inspect(other))
  }
}
