//// Format a search term with an explicit weight.

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import snippets/search_terms.{format_search_terms}

pub fn tests() -> TestSuite {
  describe("text_search", [
    it("format a search term with an explicit weight", fn() {
      // Act
      let actual = format_search_terms()

      // Assert
      actual
      |> should
      |> be_equal(#("'river':1A", "'river':A"))
      |> or_fail_with("Expected format a search term with an explicit weight")
    }),
  ])
}
