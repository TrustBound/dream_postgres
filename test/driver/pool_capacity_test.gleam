//// Pool state visible to a caller, based on checkout events and actual
//// PostgreSQL sessions. Warm every member before measuring contention.

import dream_postgres/error.{
  type Reason, NoConnection, NoDatabaseToVerify, PoolStopped, RequestNotRecorded,
}
import dream_postgres/sql_state.{InvalidPassword}
import dream_test/context.{setup}
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite, group}
import dream_test/unit.{describe, it}
import dream_test/unit_context
import driver/servers.{type Server, driver_servers, first_driver_server}
import fixtures/pool_slots.{
  Capacity, read_capacity, read_lost_server, read_overflow, read_refusal,
  read_settings, read_unavailable, read_waiter,
}
import fixtures/supervised_slots.{
  type Playback, read_interruption, read_playback, read_stopped,
}
import gleam/int.{to_string}
import gleam/list.{map}
import gleam/option.{Some}
import matchers/be_equal_parts.{be_equal_parts}

/// Observable contracts of held and queued connections.
pub fn tests() -> TestSuite {
  group("observable pool state", [
    group("backends", map(driver_servers(), server_tests)),
    checkout_tests(),
    supervised_tests(),
    playback_tests(),
    lost_server_tests(),
  ])
}

fn server_tests(server: Server) {
  describe("PostgreSQL " <> to_string(server.version), [
    it("uses the configured role, database and server", fn() {
      // Arrange
      let expected = "dream/dream_test/" <> to_string(server.version)

      // Act
      let result = read_settings(server.port)

      // Assert
      result
      |> should
      |> be_equal(Ok(expected))
      |> or_fail_with("Expected the session selected by the pool settings")
    }),
    it("uses three backends concurrently", fn() {
      // Act
      let result = read_capacity(server.port, 3)

      // Assert
      result
      |> should
      |> be_ok
      |> be_equal(Capacity(3, [0, 1, 2], [0, 1, 2], [0, 1, 2], False))
      |> or_fail_with(
        "Expected three distinct server processes and all members returned",
      )
    }),
    it("refuses a fourth checkout at the deadline", fn() {
      // Act
      let result = read_overflow(server.port, 3)

      // Assert
      result
      |> should
      |> be_ok
      |> be_equal(#(3, NoConnection))
      |> or_fail_with(
        "Expected three backends still held when the fourth attempt expires",
      )
    }),
    it("checks a query on a single held connection", fn() {
      // Act
      let result = read_capacity(server.port, 1)

      // Assert
      result
      |> should
      |> be_ok
      |> be_equal(Capacity(1, [0], [0], [0], False))
      |> or_fail_with("Expected a working query and release of the same slot")
    }),
    it("returns both held connections to the pool", fn() {
      // Act
      let result = read_capacity(server.port, 2)

      // Assert
      result
      |> should
      |> be_ok
      |> be_equal(Capacity(2, [0, 1], [0, 1], [0, 1], False))
      |> or_fail_with("Expected two available slots and no waiting checkout")
    }),
  ])
}

fn checkout_tests() {
  describe("waiting and connection failures", [
    it("checks out both members with no waiter", fn() {
      // Act
      let result = read_capacity(first_driver_server.port, 2)

      // Assert
      result
      |> should
      |> be_ok
      |> be_equal(Capacity(2, [0, 1], [0, 1], [0, 1], False))
      |> or_fail_with("Expected two held and connected slots")
    }),
    it("expires a request for the only busy slot", fn() {
      // Act
      let result = read_overflow(first_driver_server.port, 1)

      // Assert
      result
      |> should
      |> be_ok
      |> be_equal(#(1, NoConnection))
      |> or_fail_with("Expected a timed out checkout")
    }),
    it("serves a queued caller on the returned backend", fn() {
      // Act
      let result = read_waiter()

      // Assert
      result
      |> should
      |> be_ok
      |> be_equal_parts
      |> or_fail_with(
        "Expected the waiting caller to use the returning session",
      )
    }),
    it("retains the server refusal of a wrong password", fn() {
      // Act
      let result = read_refusal()

      // Assert
      result
      |> should
      |> be_ok
      |> be_equal(Some(InvalidPassword))
      |> or_fail_with("Expected SQLSTATE 28P01")
    }),
    it("retains the exact refused host and port", fn() {
      // Act
      let result = read_unavailable()

      // Assert
      result
      |> should
      |> be_ok
      |> be_equal_parts
      |> or_fail_with(
        "Expected a connection refusal at the configured endpoint",
      )
    }),
  ])
}

fn lost_server_tests() {
  unit_context.describe(
    "after losing the only server",
    setup(read_lost_server, teardown: fn(_result) { Ok(Nil) }),
    [
      unit_context.it(
        "reports the refused reconnect to the next checkout",
        fn(result: #(Reason, Reason, Reason)) {
          // Act
          let actual = result.1

          // Assert
          actual
          |> should
          |> be_equal(result.2)
          |> or_fail_with("Expected the failed reconnect in the new checkout")
        },
      ),
      unit_context.it(
        "announces the same refusal to the subscriber",
        fn(result: #(Reason, Reason, Reason)) {
          // Act
          let actual = result.0

          // Assert
          actual
          |> should
          |> be_equal(result.2)
          |> or_fail_with("Expected the same refusal in the event")
        },
      ),
    ],
  )
}

fn supervised_tests() {
  describe("a supervised pool while draining", [
    it("preserves the callback result when the manager dies", fn() {
      // Act
      let result = read_interruption()

      // Assert
      result
      |> should
      |> be_equal(Ok("original result"))
      |> or_fail_with("Expected the callback value and a usable replacement")
    }),
    it("finishes the existing callback but refuses the next checkout", fn() {
      // Act
      let result = read_stopped()

      // Assert
      result
      |> should
      |> be_equal(Ok(#("stopped", PoolStopped)))
      |> or_fail_with("Expected the original callback and then PoolStopped")
    }),
  ])
}

fn playback_tests() {
  unit_context.describe(
    "a supervised playback pool",
    setup(read_playback, teardown: fn(_result) { Ok(Nil) }),
    [
      unit_context.it(
        "uses the configured recording through its name",
        fn(playback: Playback) {
          // Act
          let actual = playback.first
          // Assert
          actual
          |> should
          |> be_equal(RequestNotRecorded("SELECT 1"))
          |> or_fail_with("Expected an empty recording")
        },
      ),
      unit_context.it(
        "does not issue a database query for validation",
        fn(playback: Playback) {
          // Act
          let actual = playback.verify
          // Assert
          actual
          |> should
          |> be_equal(NoDatabaseToVerify)
          |> or_fail_with("Expected a typed refusal before checkout")
        },
      ),
      unit_context.it("is a transient child", fn(playback: Playback) {
        // Act
        let actual = playback.policy
        // Assert
        actual
        |> should
        |> be_equal("transient")
        |> or_fail_with("Expected a transient child specification")
      }),
      unit_context.it(
        "keeps the same named client usable after a restart",
        fn(playback: Playback) {
          // Act
          let actual = playback.after
          // Assert
          actual
          |> should
          |> be_equal(RequestNotRecorded("SELECT 1"))
          |> or_fail_with("Expected the recording on the restarted pool")
        },
      ),
      unit_context.it(
        "emits no database connection events",
        fn(playback: Playback) {
          // Act
          let actual = playback.quiet
          // Assert
          actual
          |> should
          |> be_equal(True)
          |> or_fail_with("Expected no connection attempts")
        },
      ),
    ],
  )
}
