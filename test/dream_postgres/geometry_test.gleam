//// Format the shapes on a map.

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import snippets/map_features.{format_map_features}

pub fn tests() -> TestSuite {
  describe("geometry", [
    it("format the shapes on a map", fn() {
      // Act
      let actual = format_map_features()

      // Assert
      actual
      |> should
      |> be_equal([
        "(0,0)",
        "{1,-1,0}",
        "[(0,0),(1,1)]",
        "(1,1),(0,0)",
        "[(0,0),(1,1)]",
        "((0,0),(1,1),(1,0))",
        "<(0,0),2>",
      ])
      |> or_fail_with("Expected format the shapes on a map")
    }),
  ])
}
