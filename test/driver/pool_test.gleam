//// Tests for `dream_postgres/internal/driver/pool`, the pool and its holds, on the
//// driver servers of PostgreSQL 16 to 19. A test proxy between the pool
//// and the server breaks a connection on purpose, and a control
//// connection straight to the server watches and controls the server, so
//// no test sleeps.
////
//// Each describe has one kind of setup: a pool for each test, a pool
//// through a proxy for each test, a pool under a name for each test, the
//// inputs of a start, or one act that several tests check. The setups and
//// teardowns of `driver/server_pool` start and stop every pool, connection
//// and proxy.

import dream_postgres/internal/driver/connection/event.{
  type ConnectionEvent, Connected, ConnectionLost, Disconnected, SocketFailed,
}

import dream_postgres/internal/driver/connection/outcome.{type Outcome}
import dream_postgres/internal/driver/connection/request_failure.{
  type SimpleQueryError, ConnectionProcessDown, SimpleQueryRequestFailed,
}
import dream_postgres/internal/driver/pool.{stop}
import dream_postgres/internal/driver/pool/holds.{hold}
import dream_postgres/internal/driver/pool/pool_event.{
  type PoolEvent, HoldRefused, HoldWaiting, MemberConnected, MemberDisconnected,
  MemberFree, MemberHeld, MemberReplacing, MemberReturned, PoolStopping,
}
import dream_postgres/internal/driver/pool/pool_failure.{
  type HoldError, HoldDeadlinePassed, PoolStopped,
}
import dream_postgres/internal/driver/pool/pool_settings.{type PoolConfig}
import dream_postgres/internal/driver/transport.{SocketClosed}
import dream_test/context.{setup}
import dream_test/matchers.{
  be_equal, be_error, be_ok, have_length, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit_context.{
  type ContextNode, after_each, before_each, describe, group, it,
}
import driver/pool_capacity_test
import driver/pool_lifetime_test
import driver/pool_rollback_test
import driver/proxy.{
  client_end, close_client, freeze, next_kept, watch_client_end,
}
import driver/server_connection.{
  type ActOutcome, advisory_lock_sql, backend_pid, caller_answer, query_text,
  start_caller, terminate_backend, wait_for_lock_waiter,
}
import driver/server_pool.{
  type PoolSession, type ProxiedPool, backend_pid_and_time,
  connection_events_until_connected, connection_events_until_disconnected,
  dream_pool_config, exit_after_supervisor_kill, health_check_config,
  held_backend_pid, hold_connection, hold_pool_lock, kill_and_hold_again,
  kill_member, next_pool_event, pool_act_setup, pool_events_until_free,
  pool_session_setup, proxied_pool_act_setup, proxied_pool_setup, release_holder,
  release_pool_lock, simple_query_in_hold, slow_reconnect_config,
  start_idle_holder, start_test_pool, start_test_pool_configured,
  start_test_proxied_pool, start_test_proxied_pool_configured, stop_on_backend,
  stop_pool_session, stop_proxied_pool, wait_for_disconnect, wait_for_last_query,
  wait_for_pool_event,
}
import driver/servers.{first_driver_server}
import gleam/dynamic
import gleam/erlang/process.{Abnormal}
import gleam/list.{append}
import gleam/result.{flatten, map_error, try}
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

// The events of a member: one act for the start and a replacement ------------

/// What the subscribers of a pool of one connection through a proxy saw.
/// Its connection connects again only after the test. The proxy closes the
/// socket while a caller holds the connection, so the member's reset after
/// the hold finds the connection lost and replaces it.
type Replacement {
  Replacement(
    start_events: Result(List(PoolEvent), String),
    replace_events: Result(List(PoolEvent), String),
    connection_events: Result(List(ConnectionEvent(String)), String),
    backends: Result(#(String, String), String),
  )
}

/// The backend of the held connection, and the connection events up to
/// its `Disconnected`, after the proxy closed its socket.
type LostInHold {
  LostInHold(backend: String, events: List(ConnectionEvent(String)))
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
    pool_rollback_test.tests(),
    pool_tests(),
    proxied_tests(),
    start_tests(),
    drain_tests(),
    replacement_tests(),
    hold_event_tests(),
  ])
}

// With a pool of its own ------------------------------------------------------

fn pool_tests() -> TestSuite {
  describe("with a pool of its own", pool_session_setup(first_driver_server), [
    after_each(stop_pool_session),
    replace_tests(),
    health_check_tests(),
    stop_tests(),
  ])
}

fn replace_tests() -> ContextNode(PoolSession) {
  group("replacing connections", [
    before_each(start_test_pool(1, first_driver_server)),
    it(
      "never hands out a connection that the server ended",
      fn(session: PoolSession) {
        // Act
        let backends = {
          use first <- try(held_backend_pid(session.pool))
          use _terminated <- try(terminate_backend(first, session.control))
          use _lost <- try(wait_for_disconnect(session.events))
          use second <- try(held_backend_pid(session.pool))
          Ok(#(first, second))
        }

        // Assert
        backends
        |> should
        |> be_ok
        |> be_different_parts
        |> or_fail_with(
          "Expected a new backend after the server ended the first",
        )
      },
    ),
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

fn health_check_tests() -> ContextNode(PoolSession) {
  group("health checks", [
    group("every 10 milliseconds", [
      before_each(start_test_pool_configured(
        dream_pool_config(first_driver_server.port)
          |> result.map(health_check_config(_, 10, 5000)),
        1,
        first_driver_server,
      )),
      it("runs a health check on an idle connection", fn(session: PoolSession) {
        // Act
        let last_query = {
          use pid <- try(held_backend_pid(session.pool))
          wait_for_last_query(pid, "SELECT 1", session.control)
        }

        // Assert
        last_query
        |> should
        |> be_ok
        |> be_equal("SELECT 1")
        |> or_fail_with("Expected the health check query")
      }),
    ]),
    group("every 100 milliseconds", [
      before_each(start_test_pool_configured(
        dream_pool_config(first_driver_server.port)
          |> result.map(health_check_config(_, 100, 5000)),
        1,
        first_driver_server,
      )),
      it(
        "skips the health check of a connection used in the interval",
        fn(session: PoolSession) {
          // Act
          let waited_an_interval = {
            use #(pid, used_at) <- try(hold_connection(
              session.pool,
              backend_pid_and_time,
            ))
            use _checked <- try(wait_for_last_query(
              pid,
              "SELECT 1",
              session.control,
            ))
            query_text(
              "SELECT (query_start - '"
                <> used_at
                <> "'::timestamptz >= interval '100 milliseconds')::text"
                <> " FROM pg_stat_activity WHERE pid = "
                <> pid,
              session.control,
            )
          }

          // Assert
          waited_an_interval
          |> should
          |> be_ok
          |> be_equal("true")
          |> or_fail_with(
            "Expected the first health check a whole interval later",
          )
        },
      ),
    ]),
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

// Through a proxy -------------------------------------------------------------

fn proxied_tests() -> TestSuite {
  describe("through a proxy", proxied_pool_setup(first_driver_server), [
    after_each(stop_proxied_pool),
    group("with a health check deadline of 50 milliseconds", [
      before_each(
        start_test_proxied_pool_configured(
          first_driver_server,
          run: health_check_config(_, 10, 50),
        ),
      ),
      it(
        "replaces an idle connection whose health check passes its deadline",
        fn(proxied: ProxiedPool) {
          // Act
          let backends = {
            use first <- try(held_backend_pid(proxied.pool))
            let kept = freeze(proxied.proxy)
            use _health_check <- try(next_kept(kept))
            use second <- try(held_backend_pid(proxied.pool))
            Ok(#(first, second))
          }

          // Assert
          backends
          |> should
          |> be_ok
          |> be_different_parts
          |> or_fail_with(
            "Expected a new backend after the health check failed",
          )
        },
      ),
    ]),
    group("with a health check and a slow reconnect", [
      before_each(start_test_proxied_pool_configured(
        first_driver_server,
        run: checked_and_slow_config,
      )),
      it(
        "drops the events of a connection that it replaced",
        fn(proxied: ProxiedPool) {
          // Act
          let backends = {
            use first <- try(held_backend_pid(proxied.pool))
            let kept = freeze(proxied.proxy)
            use _health_check <- try(next_kept(kept))
            close_client(proxied.proxy)
            use second <- try(held_backend_pid(proxied.pool))
            Ok(#(first, second))
          }

          // Assert
          backends
          |> should
          |> be_ok
          |> be_different_parts
          |> or_fail_with("Expected a new backend that the pool hands out")
        },
      ),
    ]),
    group("with the dream settings", [
      before_each(start_test_proxied_pool(first_driver_server)),
      it(
        "sends Terminate on each connection when it stops",
        fn(proxied: ProxiedPool) {
          // Act
          let last_bytes = {
            use _backend <- try(held_backend_pid(proxied.pool))
            let watch = watch_client_end(proxied.proxy)
            stop(proxied.pool, 1000)
            Ok(client_end(watch))
          }

          // Assert
          last_bytes
          |> should
          |> be_ok
          |> be_equal(<<"X", 4:32>>)
          |> or_fail_with("Expected a Terminate as the last bytes")
        },
      ),
    ]),
  ])
}

/// A health check every 10 milliseconds, and connections that connect
/// again only after the test, so a replaced connection's Disconnected
/// waits in the member's mailbox.
fn checked_and_slow_config(config: PoolConfig(Nil)) -> PoolConfig(Nil) {
  config |> health_check_config(10, 5000) |> slow_reconnect_config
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

fn replace_lost_connection(
  proxied: ProxiedPool,
) -> Result(Replacement, String) {
  let start_events = pool_events_until_free(proxied.pool_events, 0)
  use _first_connected <- try(connection_events_until_connected(proxied.events))
  use lost <- try(
    hold(proxied.pool, 5000, fn(connection) {
      use backend <- try(backend_pid(connection))
      close_client(proxied.proxy)
      connection_events_until_disconnected(proxied.events)
      |> result.map(LostInHold(backend, _))
    })
    |> map_error(inspect)
    |> flatten,
  )
  let replace_events = pool_events_until_free(proxied.pool_events, 0)
  let connection_events =
    connection_events_until_connected(proxied.events)
    |> result.map(append(lost.events, _))
  let backends =
    held_backend_pid(proxied.pool)
    |> result.map(fn(second) { #(lost.backend, second) })
  Ok(Replacement(start_events:, replace_events:, connection_events:, backends:))
}

fn replacement_tests() -> TestSuite {
  describe(
    "a member that replaces its lost connection",
    proxied_pool_act_setup(
      slow_reconnect_config,
      first_driver_server,
      run: replace_lost_connection,
    ),
    [
      it(
        "tells MemberConnected, then MemberFree, when it starts",
        fn(shared: ActOutcome(ProxiedPool, Replacement)) {
          // Act
          let actual_value = shared.outcome.start_events

          // Assert
          actual_value
          |> should
          |> be_ok
          |> be_equal([MemberConnected(0), MemberFree(0)])
          |> or_fail_with("Expected MemberConnected, then MemberFree")
        },
      ),
      it(
        "tells the hold, the loss, the replacement and MemberFree",
        fn(shared: ActOutcome(ProxiedPool, Replacement)) {
          // Act
          let actual_value = shared.outcome.replace_events

          // Assert
          actual_value
          |> should
          |> be_ok
          |> be_equal([
            MemberHeld(0),
            MemberDisconnected(0, ConnectionLost(SocketFailed(SocketClosed))),
            MemberReturned(0),
            MemberReplacing(0),
            MemberConnected(0),
            MemberFree(0),
          ])
          |> or_fail_with(
            "Expected the pool events of a hold and a replacement",
          )
        },
      ),
      it(
        "gives the old process's Disconnected, then the new one's Connected",
        fn(shared: ActOutcome(ProxiedPool, Replacement)) {
          // Act
          let actual_value = shared.outcome.connection_events

          // Assert
          actual_value
          |> should
          |> be_ok
          |> be_equal([
            Disconnected(ConnectionLost(SocketFailed(SocketClosed))),
            Connected,
          ])
          |> or_fail_with("Expected each process to speak for itself")
        },
      ),
      it(
        "hands out the new connection",
        fn(shared: ActOutcome(ProxiedPool, Replacement)) {
          // Act
          let actual_value = shared.outcome.backends

          // Assert
          actual_value
          |> should
          |> be_ok
          |> be_different_parts
          |> or_fail_with("Expected a new backend after the replacement")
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
