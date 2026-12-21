//// Format calendar months separately from days and seconds.

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import snippets/billing_interval.{format_billing_interval}

pub fn tests() -> TestSuite {
  describe("time", [
    it("format calendar months separately from days and seconds", fn() {
      // Act
      let actual = format_billing_interval()

      // Assert
      actual
      |> should
      |> be_equal("1 year 2 mons 3 days 01:02:03.000004")
      |> or_fail_with(
        "Expected format calendar months separately from days and seconds",
      )
    }),
  ])
}
