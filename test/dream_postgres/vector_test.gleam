//// Format a dense embedding at two precisions.

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import snippets/embedding.{format_embedding}
import snippets/sparse_embedding.{format_sparse_embedding}

pub fn tests() -> TestSuite {
  describe("vector", [
    it("format a dense embedding at two precisions", fn() {
      // Act
      let actual = format_embedding()

      // Assert
      actual
      |> should
      |> be_equal(Ok(#("[1,0]", "[1,0]", [1.0, 0.0])))
      |> or_fail_with("Expected format a dense embedding at two precisions")
    }),
    it("shows one-based indices in the server text", fn() {
      // Act
      let text = format_sparse_embedding()

      // Assert
      text
      |> should
      |> be_equal(Ok(#("{2:1}/3", [#(1, 1.0)])))
      |> or_fail_with("Expected index one in Gleam and two in PostgreSQL")
    }),
  ])
}
