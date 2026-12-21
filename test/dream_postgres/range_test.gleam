//// Format a half-open week.

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import snippets/week.{format_week}

pub fn tests() -> TestSuite {
  describe("range", [
    it("format a half-open week", fn() {
      // Act
      let actual = format_week()

      // Assert
      actual
      |> should
      |> be_equal("[1,8)")
      |> or_fail_with("Expected format a half-open week")
    }),
  ])
}
