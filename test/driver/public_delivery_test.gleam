//// Verify the observable result of each delivery. SQL errors, a closed
//// backend, or an unexpected second notification fail the test.

import dream_postgres/config.{
  Connected, Free, Held, Reconnected, Replacing, Returned,
}
import dream_test/context.{setup}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite, group}
import dream_test/unit
import dream_test/unit_context.{describe, it}
import fixtures/notice_listeners.{
  type Report, read_after_exit, read_after_unregister, read_remaining,
}
import fixtures/subscribers.{
  type Replacement, type Signals, read_after_failure, read_after_reconnect,
  read_after_replacement, read_signals, read_without_events,
}
import gleam/list.{contains}

/// Verify normal delivery and the loss of a named receiver.
pub fn tests() -> TestSuite {
  group("public delivery", [
    working(),
    missing(),
    members(),
    reconnected(),
    replaced(),
    remaining(),
    last_subscriber(),
  ])
}

fn observe(read) {
  setup(read, teardown: fn(_result) { Ok(Nil) })
}

fn working() {
  describe("a warning inside a checkout", observe(read_signals), [
    it("keeps the original backend", fn(observed: Signals) {
      // Act
      let actual = observed.same_backend

      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with("Expected the original connection after delivery")
    }),
    it("sends the SQLSTATE", fn(observed: Signals) {
      // Act
      let actual = observed.code

      // Assert
      actual
      |> should
      |> be_equal("01000")
      |> or_fail_with("Expected the general warning code")
    }),
    it("sends the warning text", fn(observed: Signals) {
      // Act
      let actual = observed.message

      // Assert
      actual
      |> should
      |> be_equal("through a sink")
      |> or_fail_with("Expected the warning from the server")
    }),
    it("reports the first connected slot", fn(observed: Signals) {
      // Act
      let actual = contains(observed.events, Connected(0))

      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with("Expected Connected for slot zero")
    }),
    it("reports checkout and return", fn(observed: Signals) {
      // Act
      let actual =
        contains(observed.events, Held(0))
        && contains(observed.events, Returned(0))

      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with("Expected both lease events")
    }),
  ])
}

fn missing() {
  describe(
    "an event recipient with no registered owner",
    observe(read_without_events),
    [
      it("keeps serving checkouts", fn(observed: Signals) {
        // Act
        let actual = observed.same_backend

        // Assert
        actual
        |> should
        |> be_equal(True)
        |> or_fail_with("Expected a working connection")
      }),
      it("still sends notices to the other subject", fn(observed: Signals) {
        // Act
        let actual = observed.message

        // Assert
        actual
        |> should
        |> be_equal("through a sink")
        |> or_fail_with("Expected the server warning")
      }),
      it("retains the warning code", fn(observed: Signals) {
        // Act
        let actual = observed.code

        // Assert
        actual
        |> should
        |> be_equal("01000")
        |> or_fail_with("Expected the original SQLSTATE")
      }),
    ],
  )
}

fn members() {
  describe("registration after a failed notice", observe(read_after_failure), [
    it("holds two different backends", fn(observed: Replacement) {
      // Act
      let actual = observed.different

      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with("Expected two distinct PostgreSQL sessions")
    }),
    it("continues on the original backend", fn(observed: Replacement) {
      // Act
      let actual = observed.before

      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with("Expected the same backend after both notices")
    }),
    it("serves the other backend", fn(observed: Replacement) {
      // Act
      let actual = observed.after

      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with("Expected the second backend to stay connected")
    }),
    it("does not resume the dropped subscription", fn(observed: Replacement) {
      // Act
      let actual = observed.retried

      // Assert
      actual
      |> should
      |> be_equal(False)
      |> or_fail_with("Expected no message after reregistration")
    }),
    it("reports activity on both slots", fn(observed: Replacement) {
      // Act
      let actual =
        contains(observed.events, Free(0)) && contains(observed.events, Free(1))

      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with("Expected each slot to become available")
    }),
  ])
}

fn reconnected() {
  describe(
    "a new backend after a dropped notice",
    observe(read_after_reconnect),
    [
      it("opens another server session", fn(observed: Replacement) {
        // Act
        let actual = observed.different

        // Assert
        actual
        |> should
        |> be_equal(True)
        |> or_fail_with("Expected a new backend PID")
      }),
      it(
        "reports the reconnect to the surviving recipient",
        fn(observed: Replacement) {
          // Act
          let actual = contains(observed.events, Reconnected(0))

          // Assert
          actual
          |> should
          |> be_equal(True)
          |> or_fail_with("Expected a reconnect event")
        },
      ),
      it("keeps the new backend after a warning", fn(observed: Replacement) {
        // Act
        let actual = observed.after

        // Assert
        actual
        |> should
        |> be_equal(True)
        |> or_fail_with("Expected the new backend to stay connected")
      }),
      it("does not retry the failed destination", fn(observed: Replacement) {
        // Act
        let actual = observed.retried

        // Assert
        actual
        |> should
        |> be_equal(False)
        |> or_fail_with("Expected no notice after reconnect")
      }),
    ],
  )
}

fn replaced() {
  describe(
    "the member after a rollback timeout",
    observe(read_after_replacement),
    [
      it("reports the replacement", fn(observed: Replacement) {
        // Act
        let changed = contains(observed.events, Replacing(0))

        // Assert
        changed
        |> should
        |> be_equal(True)
        |> or_fail_with("Expected the stalled member to be replaced")
      }),
      it("runs on another backend", fn(observed: Replacement) {
        // Act
        let result = #(observed.different, observed.after)

        // Assert
        result
        |> should
        |> be_equal(#(True, True))
        |> or_fail_with("Expected a new stable backend")
      }),
      it("keeps the failed recipient dropped", fn(observed: Replacement) {
        // Act
        let retried = observed.retried

        // Assert
        retried
        |> should
        |> be_equal(False)
        |> or_fail_with("Expected no notice on the newly registered name")
      }),
    ],
  )
}

fn remaining() {
  describe("the remaining subscriber", observe(read_remaining), [
    it("receives the original notification", fn(observed: Report) {
      // Act
      let actual = observed.first

      // Assert
      actual
      |> should
      |> be_equal("first")
      |> or_fail_with("Expected the first payload")
    }),
    it("receives the next notification", fn(observed: Report) {
      // Act
      let actual = observed.second

      // Assert
      actual
      |> should
      |> be_equal("second")
      |> or_fail_with("Expected the second payload")
    }),
    it("shares the channel with a new subscriber", fn(observed: Report) {
      // Act
      let actual = observed.later

      // Assert
      actual
      |> should
      |> be_equal("second")
      |> or_fail_with("Expected notification of the new recipient")
    }),
    it("leaves the failed subscription ended", fn(observed: Report) {
      // Act
      let actual = observed.retried

      // Assert
      actual
      |> should
      |> be_equal(False)
      |> or_fail_with("Expected no retry when the name is registered again")
    }),
  ])
}

fn last_subscriber() {
  unit.describe("the last recipient", [
    unit.it("unlistens after a failed delivery", fn() {
      // Act
      let actual = read_after_unregister()

      // Assert
      actual
      |> should
      |> be_equal(Ok(Nil))
      |> or_fail_with("Expected UNLISTEN for the isolated channel")
    }),
    unit.it("unlistens after the subscriber exits", fn() {
      // Act
      let actual = read_after_exit()

      // Assert
      actual
      |> should
      |> be_equal(Ok(Nil))
      |> or_fail_with("Expected UNLISTEN for the isolated channel")
    }),
  ])
}
