//// Pool capacity, session recovery and the lifecycle of supervised
//// connections. Each scenario owns its sessions and any proxies.

import dream_postgres/internal/driver/connection/outcome.{type Outcome}
import dream_postgres/internal/driver/connection/request_failure.{
  type SimpleQueryError, ConnectionProcessDown, SimpleQueryRequestFailed,
}
import dream_postgres/internal/driver/pool.{stop}
import dream_postgres/internal/driver/pool/holds.{hold}
import dream_postgres/internal/driver/pool/pool_event.{
  type PoolEvent, HoldRefused, HoldWaiting, MemberFree, MemberHeld,
  MemberReturned, PoolStopping,
}
import dream_postgres/internal/driver/pool/pool_failure.{
  type HoldError, HoldDeadlinePassed, PoolStopped,
}
import dream_postgres/internal/driver/pool/pool_settings.{type PoolConfig}
import dream_test/context.{setup}
import dream_test/matchers.{
  be_equal, be_error, be_ok, have_length, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit_context.{
  type ContextNode, after_each, before_each, describe, group, it,
}
import driver/member_health_test
import driver/pool_capacity_test
import driver/pool_lifetime_test
import driver/pool_rollback_test
import driver/server_connection.{
  type ActOutcome, advisory_lock_sql, backend_pid, caller_answer, start_caller,
  wait_for_lock_waiter,
}
import driver/server_pool.{
  type PoolSession, dream_pool_config, exit_after_supervisor_kill,
  held_backend_pid, hold_connection, hold_pool_lock, kill_and_hold_again,
  kill_member, next_pool_event, pool_act_setup, pool_session_setup,
  release_holder, release_pool_lock, simple_query_in_hold, start_idle_holder,
  start_test_pool, stop_on_backend, stop_pool_session, wait_for_pool_event,
}

import driver/servers.{first_driver_server}
import gleam/dynamic
import gleam/erlang/process.{Abnormal}
import gleam/result.{map_error, try}
import gleam/string.{inspect}
import matchers/be_different_parts.{be_different_parts}
import matchers/be_equal_parts.{be_equal_parts}

// A drain: one act for three tests --------------------------------------------

type Drain {
  Drain(
    refused: Result(Result(String, String), HoldError),
    finished: Result(
      Result(Result(List(Outcome(String)), SimpleQueryError(String)), HoldError),
      String,
    ),
    stopped: Result(Nil, String),
  )
}

// The events of holds and a stop: one act ------------------------------------

/// A pool of one connection: a hold takes the connection, a second hold
/// waits and passes its deadline, a stop starts while the first hold runs,
/// a hold after the stop is refused, and the first hold ends.
type HoldsAndStop {
  HoldsAndStop(
    events: List(PoolEvent),
    timed_out: Result(Result(String, String), HoldError),
    after_stop: Result(Result(String, String), HoldError),
  )
}

/// The tests of the pool. The describes run one after the other; the
/// tests of one describe run at the same time.
pub fn tests() -> TestSuite {
  suite.group("dream_postgres/internal/driver/pool", [
    pool_capacity_test.tests(),
    pool_lifetime_test.tests(),
    member_health_test.tests(),
    pool_rollback_test.tests(),
    pool_tests(),
    start_tests(),
    drain_tests(),
    hold_event_tests(),
  ])
}

// With a pool of its own ------------------------------------------------------

fn pool_tests() -> TestSuite {
  describe("with a pool of its own", pool_session_setup(first_driver_server), [
    after_each(stop_pool_session),
    replace_tests(),
    stop_tests(),
  ])
}

fn replace_tests() -> ContextNode(PoolSession) {
  group("replacing connections", [
    before_each(start_test_pool(1, first_driver_server)),
    it(
      "replaces a connection whose process was killed during a hold",
      fn(session: PoolSession) {
        // Act
        let backends =
          hold_connection(session.pool, kill_and_hold_again(session.pool))

        // Assert
        backends
        |> should
        |> be_ok
        |> be_different_parts
        |> or_fail_with("Expected a new backend inside the first hold")
      },
    ),
    it(
      "keeps the new connection after the hold of the killed one ends",
      fn(session: PoolSession) {
        // Act
        let backends = {
          use inside <- try(hold_connection(
            session.pool,
            kill_and_hold_again(session.pool),
          ))
          use after <- try(held_backend_pid(session.pool))
          Ok(#(inside.1, after))
        }

        // Assert
        backends
        |> should
        |> be_ok
        |> be_equal_parts
        |> or_fail_with("Expected the new backend to stay after the first hold")
      },
    ),
    it(
      "replaces a connection that its holder stopped",
      fn(session: PoolSession) {
        // Act
        let backends = {
          use first <- try(hold_connection(session.pool, stop_on_backend))
          use second <- try(held_backend_pid(session.pool))
          Ok(#(first, second))
        }

        // Assert
        backends
        |> should
        |> be_ok
        |> be_different_parts
        |> or_fail_with(
          "Expected a new backend after the holder stopped the first",
        )
      },
    ),
    it("starts a member again after it was killed", fn(session: PoolSession) {
      // Act
      let backends = {
        use first <- try(held_backend_pid(session.pool))
        use _killed <- try(kill_member(session.pool))
        use second <- try(held_backend_pid(session.pool))
        Ok(#(first, second))
      }

      // Assert
      backends
      |> should
      |> be_ok
      |> be_different_parts
      |> or_fail_with("Expected a new backend from the new member")
    }),
  ])
}

fn stop_tests() -> ContextNode(PoolSession) {
  group("stopping", [
    before_each(start_test_pool(1, first_driver_server)),
    group("while the control connection holds the lock", [
      before_each(hold_pool_lock),
      it("closes a running hold at the deadline", fn(session: PoolSession) {
        // Act
        let answer = {
          let running =
            start_caller(simple_query_in_hold(
              session.pool,
              advisory_lock_sql(session.lock_key),
            ))
          use _waited <- try(wait_for_lock_waiter(
            session.lock_key,
            session.control,
          ))
          stop(session.pool, 20)
          let ended = caller_answer(running)
          use _unlocked <- try(release_pool_lock(session))
          ended
        }

        // Assert
        answer
        |> should
        |> be_ok
        |> be_ok
        |> be_error
        |> be_equal(SimpleQueryRequestFailed(ConnectionProcessDown))
        |> or_fail_with("Expected the hold's command to end with the pool")
      }),
    ]),
  ])
}

fn start_tests() -> TestSuite {
  describe(
    "starting",
    setup(
      setup: fn() { dream_pool_config(first_driver_server.port) },
      teardown: fn(_config) { Ok(Nil) },
    ),
    [
      it(
        "stops with an error when the supervisor of its members stops",
        fn(settings: PoolConfig(Nil)) {
          // Act
          let reason = exit_after_supervisor_kill(settings)

          // Assert
          reason
          |> should
          |> be_ok
          |> be_equal(Abnormal(dynamic.string("a process of the pool stopped")))
          |> or_fail_with("Expected the pool to stop with an error")
        },
      ),
    ],
  )
}

/// A hold waits on an advisory lock while the pool stops. The pool
/// refuses each checkout that comes after the stop, and closes only after
/// the hold finished.
fn drain_running_hold(session: PoolSession) -> Result(Drain, String) {
  use _locked <- try(hold_pool_lock(session))
  let running =
    start_caller(simple_query_in_hold(
      session.pool,
      advisory_lock_sql(session.lock_key),
    ))
  use _waited <- try(wait_for_lock_waiter(session.lock_key, session.control))
  let stopper = start_caller(fn() { stop(session.pool, 5000) })
  use Nil <- try(wait_for_pool_event(session.pool_events, PoolStopping))
  let refused = hold(session.pool, 5000, backend_pid)
  use _unlocked <- try(release_pool_lock(session))
  let finished = caller_answer(running)
  Ok(Drain(refused:, finished:, stopped: caller_answer(stopper)))
}

fn drain_tests() -> TestSuite {
  describe(
    "a drain",
    pool_act_setup(first_driver_server, run: drain_running_hold),
    [
      it(
        "lets a running hold finish when it stops",
        fn(shared: ActOutcome(PoolSession, Drain)) {
          // Act
          let actual_value = shared.outcome.finished

          // Assert
          actual_value
          |> should
          |> be_ok
          |> be_ok
          |> be_ok
          |> have_length(1)
          |> or_fail_with("Expected the hold to finish before the pool closed")
        },
      ),
      it(
        "refuses a checkout while it stops",
        fn(shared: ActOutcome(PoolSession, Drain)) {
          // Act
          let actual_value = shared.outcome.refused

          // Assert
          actual_value
          |> should
          |> be_error
          |> be_equal(PoolStopped)
          |> or_fail_with("Expected PoolStopped for a checkout after the stop")
        },
      ),
      it(
        "closes after the running hold finished",
        fn(shared: ActOutcome(PoolSession, Drain)) {
          // Act
          let actual_value = shared.outcome.stopped

          // Assert
          actual_value
          |> should
          |> be_ok
          |> be_equal(Nil)
          |> or_fail_with("Expected the stop to end after the hold")
        },
      ),
    ],
  )
}

fn walk_holds_and_stop(session: PoolSession) -> Result(HoldsAndStop, String) {
  use Nil <- try(wait_for_pool_event(session.pool_events, MemberFree(0)))
  use holder <- try(start_idle_holder(session.pool))
  use held <- try(next_pool_event(session.pool_events))
  let timed_out = hold(session.pool, 50, backend_pid)
  use waiting <- try(next_pool_event(session.pool_events))
  use refused <- try(next_pool_event(session.pool_events))
  let stopper = start_caller(fn() { stop(session.pool, 5000) })
  use stopping <- try(next_pool_event(session.pool_events))
  let after_stop = hold(session.pool, 5000, backend_pid)
  use late_refused <- try(next_pool_event(session.pool_events))
  use Nil <- try(release_holder(holder))
  use returned <- try(next_pool_event(session.pool_events))
  use Nil <- try(caller_answer(stopper) |> map_error(inspect))
  Ok(HoldsAndStop(
    events: [held, waiting, refused, stopping, late_refused, returned],
    timed_out:,
    after_stop:,
  ))
}

fn hold_event_tests() -> TestSuite {
  describe(
    "the events of holds and a stop",
    pool_act_setup(first_driver_server, run: walk_holds_and_stop),
    [
      it(
        "tells each hold, wait, refusal, stop and return, in order",
        fn(shared: ActOutcome(PoolSession, HoldsAndStop)) {
          // Act
          let actual_value = shared.outcome.events

          // Assert
          actual_value
          |> should
          |> be_equal([
            MemberHeld(0),
            HoldWaiting(1),
            HoldRefused(HoldDeadlinePassed),
            PoolStopping,
            HoldRefused(PoolStopped),
            MemberReturned(0),
          ])
          |> or_fail_with("Expected the pool events in their order")
        },
      ),
      it(
        "refuses the waiting hold at its deadline",
        fn(shared: ActOutcome(PoolSession, HoldsAndStop)) {
          // Act
          let actual_value = shared.outcome.timed_out

          // Assert
          actual_value
          |> should
          |> be_error
          |> be_equal(HoldDeadlinePassed)
          |> or_fail_with("Expected HoldDeadlinePassed")
        },
      ),
      it(
        "refuses a hold after the stop",
        fn(shared: ActOutcome(PoolSession, HoldsAndStop)) {
          // Act
          let actual_value = shared.outcome.after_stop

          // Assert
          actual_value
          |> should
          |> be_error
          |> be_equal(PoolStopped)
          |> or_fail_with("Expected PoolStopped")
        },
      ),
    ],
  )
}
