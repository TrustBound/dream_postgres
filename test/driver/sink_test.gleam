//// Application deliveries to registered names and independent recipients.
//// Exercise both normal operation and changes in destination ownership.

import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite, group}
import dream_test/unit.{describe, it}
import driver/public_delivery_test
import fixtures/subscribers.{read_later_events, warn_without_receiver}
import matchers/be_equal_parts.{be_equal_parts}

/// The tests of the sinks.
pub fn tests() -> TestSuite {
  group("dream_postgres/internal/driver/sink", [
    describe("named recipients", [
      it(
        "does not resume a failed pool subscription on the next checkout",
        fn() {
          // Act
          let events = read_later_events()

          // Assert
          events
          |> should
          |> be_equal(Ok([]))
          |> or_fail_with("Expected no events after the name returned")
        },
      ),
      it("keeps the same backend when a notice has no receiver", fn() {
        // Act
        let result = warn_without_receiver()

        // Assert
        result
        |> should
        |> be_ok
        |> be_equal_parts
        |> or_fail_with("Expected the same backend after sending a notice")
      }),
    ]),
    public_delivery_test.tests(),
  ])
}
