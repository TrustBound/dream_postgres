//// Public pool behavior.

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import snippets/service_handles.{create_handles}

pub fn tests() -> TestSuite {
  describe("pool", [
    it("distinct handles for two services", fn() {
      // Act
      let value = create_handles() == create_handles()

      // Assert
      value
      |> should
      |> be_equal(False)
      |> or_fail_with("Expected distinct handles for two services")
    }),
  ])
}
