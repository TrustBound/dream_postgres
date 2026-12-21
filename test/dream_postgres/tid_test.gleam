//// Format the second row slot of block fifteen.

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import snippets/row_location.{format_row_location}

pub fn tests() -> TestSuite {
  describe("tid", [
    it("format the second row slot of block fifteen", fn() {
      // Act
      let actual = format_row_location()

      // Assert
      actual
      |> should
      |> be_equal("(15,2)")
      |> or_fail_with("Expected format the second row slot of block fifteen")
    }),
  ])
}
