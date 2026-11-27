//// Proves the round trip of the workload file.

import bench/workload.{
  UnknownFormatVersion, WorkloadEmpty, workload_from_text, workload_to_text,
}
import dream_test/matchers.{
  be_equal, be_error, contain_string, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/sample_workload.{sample_workload}
import gleam/string.{replace}

/// The tests of the workload file.
pub fn tests() -> TestSuite {
  describe("the workload file", [
    it("reads back the workload that it wrote", fn() {
      // Arrange
      let text = workload_to_text(sample_workload())

      // Act
      let read_back = workload_from_text(text)

      // Assert
      read_back
      |> should
      |> be_equal(Ok(sample_workload()))
      |> or_fail_with("Expected every step, type, value and source back")
    }),
    it("writes the seed in the header line", fn() {
      // Arrange
      let workload = sample_workload()

      // Act
      let text = workload_to_text(workload)

      // Assert
      text
      |> should
      |> contain_string("\"method\":\"generated\",\"seed\":831")
      |> or_fail_with("Expected the method and the seed in the header")
    }),
    it("refuses a file of another format version", fn() {
      // Arrange
      let text =
        workload_to_text(sample_workload())
        |> replace("\"version\":1", "\"version\":2")

      // Act
      let read_back = workload_from_text(text)

      // Assert
      read_back
      |> should
      |> be_error
      |> be_equal(UnknownFormatVersion(2))
      |> or_fail_with("Expected version 2 to be refused")
    }),
    it("refuses an empty file", fn() {
      // Arrange
      let text = "\n\n"

      // Act
      let read_back = workload_from_text(text)

      // Assert
      read_back
      |> should
      |> be_error
      |> be_equal(WorkloadEmpty)
      |> or_fail_with("Expected an empty file to be refused")
    }),
  ])
}
