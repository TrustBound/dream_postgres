//// Proves the workload maker: resets, reused values, generated values,
//// skipped statements and the seed in the header.

import bench/fixture.{RecordedBytes, RecordedInteger, parse_fixture}
import bench/parameter_type.{SmallIntegerType, UuidType}
import bench/random.{new}
import bench/workload.{
  BytesValue, Generated, Header, ResetStep, Reused, SkippedStep,
  StatementNotDescribed, format_version,
}
import bench/workload_maker.{
  Candidate, fill_parameters, is_reset, make_workload, method_name, reuse_value,
}
import dream_test/matchers.{
  be_equal, be_error, be_ok, be_true, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/recorded_queries.{
  inserted_id, recorded_file_text, statement_shapes, truncate_sql,
  undescribed_sql,
}
import gleam/result.{map}
import matchers/extract_filled_parameters.{extract_filled_parameters}
import matchers/extract_first_session_steps.{extract_first_session_steps}
import matchers/extract_header.{extract_header}
import matchers/extract_run_parameters.{extract_run_parameters}
import matchers/extract_sources.{extract_sources}
import matchers/extract_step_at.{extract_step_at}
import matchers/extract_values.{extract_values}

/// The tests of the workload maker.
pub fn tests() -> TestSuite {
  describe("making the workload", [
    it("makes a TRUNCATE a reset step", fn() {
      // Arrange
      let fixtures = parse_fixture("users.json", recorded_file_text())

      // Act
      let workload =
        map(fixtures, fn(fixture) {
          make_workload([fixture], statement_shapes(), 7, "db")
        })

      // Assert
      workload
      |> should
      |> be_ok
      |> extract_first_session_steps
      |> extract_step_at(0)
      |> be_equal(ResetStep(truncate_sql))
      |> or_fail_with("Expected the TRUNCATE as a reset step")
    }),
    it("reuses the id that an earlier INSERT ... RETURNING gave", fn() {
      // Arrange
      let fixtures = parse_fixture("users.json", recorded_file_text())

      // Act
      let workload =
        map(fixtures, fn(fixture) {
          make_workload([fixture], statement_shapes(), 7, "db")
        })

      // Assert
      workload
      |> should
      |> be_ok
      |> extract_first_session_steps
      |> extract_step_at(2)
      |> extract_run_parameters
      |> extract_sources
      |> be_equal([Reused(step: 1, row: 0, column: 0)])
      |> or_fail_with("Expected the id of step 1, row 0, column 0")
    }),
    it("stores the recorded id as the value of a reused parameter", fn() {
      // Arrange
      let fixtures = parse_fixture("users.json", recorded_file_text())

      // Act
      let workload =
        map(fixtures, fn(fixture) {
          make_workload([fixture], statement_shapes(), 7, "db")
        })

      // Assert
      workload
      |> should
      |> be_ok
      |> extract_first_session_steps
      |> extract_step_at(2)
      |> extract_run_parameters
      |> extract_values
      |> be_equal([BytesValue(inserted_id())])
      |> or_fail_with("Expected the recorded id as the stored value")
    }),
    it("generates a value when no earlier value fits its type", fn() {
      // Arrange
      let fixtures = parse_fixture("users.json", recorded_file_text())

      // Act
      let workload =
        map(fixtures, fn(fixture) {
          make_workload([fixture], statement_shapes(), 7, "db")
        })

      // Assert
      workload
      |> should
      |> be_ok
      |> extract_first_session_steps
      |> extract_step_at(1)
      |> extract_run_parameters
      |> extract_sources
      |> be_equal([Generated])
      |> or_fail_with("Expected a generated text value")
    }),
    it("skips a statement that has no shape", fn() {
      // Arrange
      let fixtures = parse_fixture("users.json", recorded_file_text())

      // Act
      let workload =
        map(fixtures, fn(fixture) {
          make_workload([fixture], statement_shapes(), 7, "db")
        })

      // Assert
      workload
      |> should
      |> be_ok
      |> extract_first_session_steps
      |> extract_step_at(4)
      |> be_equal(SkippedStep(undescribed_sql, StatementNotDescribed))
      |> or_fail_with("Expected the statement with no shape to be skipped")
    }),
    it("records the seed and the method in the header", fn() {
      // Arrange
      let fixtures = parse_fixture("users.json", recorded_file_text())

      // Act
      let workload =
        map(fixtures, fn(fixture) {
          make_workload([fixture], statement_shapes(), 7, "db")
        })

      // Assert
      workload
      |> should
      |> be_ok
      |> extract_header
      |> be_equal(Header(format_version, method_name, 7, "db"))
      |> or_fail_with("Expected seed 7 and the generated method")
    }),
    it("gives the second uuid parameter the value before the newest", fn() {
      // Arrange
      let newest = Candidate(3, 0, 0, RecordedBytes(<<1:128>>))
      let older = Candidate(1, 0, 0, RecordedBytes(<<2:128>>))

      // Act
      let filled =
        fill_parameters([UuidType, UuidType], [newest, older], new(1))

      // Assert
      filled
      |> should
      |> extract_filled_parameters
      |> extract_sources
      |> be_equal([Reused(3, 0, 0), Reused(1, 0, 0)])
      |> or_fail_with("Expected the newest id, then the one before it")
    }),
    it("does not reuse an integer outside the range of int2", fn() {
      // Arrange
      let value = RecordedInteger(40_000)

      // Act
      let reused = reuse_value(SmallIntegerType, value)

      // Assert
      reused
      |> should
      |> be_error
      |> or_fail_with("Expected 40000 not to fit an int2")
    }),
    it("sees a TRUNCATE after leading comment lines as a reset", fn() {
      // Arrange
      let sql = "-- name: reset\n  -- all tables\ntruncate table users"

      // Act
      let reset = is_reset(sql)

      // Assert
      reset
      |> should
      |> be_true
      |> or_fail_with("Expected the commented TRUNCATE to be a reset")
    }),
  ])
}
