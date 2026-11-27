//// Proves the parsing of the proxy's fixture files.

import bench/fixture.{
  RecordedBoolean, RecordedBytes, RecordedFailure, RecordedFloat,
  RecordedInteger, RecordedNull, RecordedSuccess, parse_fixture,
}
import dream_test/matchers.{be_equal, be_error, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/recorded_queries.{
  failing_insert_sql, insert_returning_sql, inserted_id, recorded_file_text,
  select_by_id_sql, truncate_sql, undescribed_sql, unknown_value_type_text,
}
import matchers/extract_query_sqls.{extract_query_sqls}
import matchers/extract_response_at.{extract_response_at}

/// The tests of the fixture parser.
pub fn tests() -> TestSuite {
  describe("parsing a fixture file", [
    it("keeps the SQL of each query in order", fn() {
      // Arrange
      let text = recorded_file_text()

      // Act
      let parsed = parse_fixture("users.json", text)

      // Assert
      parsed
      |> should
      |> be_ok
      |> extract_query_sqls
      |> be_equal([
        truncate_sql,
        insert_returning_sql,
        select_by_id_sql,
        failing_insert_sql,
        undescribed_sql,
      ])
      |> or_fail_with("Expected the SQL of the five queries in order")
    }),
    it("reads a base 16 BitArray value as its bytes", fn() {
      // Arrange
      let text = recorded_file_text()

      // Act
      let parsed = parse_fixture("users.json", text)

      // Assert
      parsed
      |> should
      |> be_ok
      |> extract_response_at(1)
      |> be_equal(RecordedSuccess(1, [[RecordedBytes(inserted_id())]]))
      |> or_fail_with("Expected the inserted id as 16 bytes")
    }),
    it("reads each value type of a row in column order", fn() {
      // Arrange
      let text = recorded_file_text()

      // Act
      let parsed = parse_fixture("users.json", text)

      // Assert
      parsed
      |> should
      |> be_ok
      |> extract_response_at(2)
      |> be_equal(
        RecordedSuccess(1, [
          [
            RecordedBytes(inserted_id()),
            RecordedBoolean(True),
            RecordedFloat(11.5),
            RecordedInteger(3),
            RecordedNull,
          ],
        ]),
      )
      |> or_fail_with("Expected the bytes, Bool, Float, Int and Nil values")
    }),
    it("reads an error response with its code, name and message", fn() {
      // Arrange
      let text = recorded_file_text()

      // Act
      let parsed = parse_fixture("users.json", text)

      // Assert
      parsed
      |> should
      |> be_ok
      |> extract_response_at(3)
      |> be_equal(RecordedFailure("QUERY_ERROR", "query_error", "duplicate key"))
      |> or_fail_with("Expected the recorded failure")
    }),
    it("refuses a value type that the recorder never writes", fn() {
      // Arrange
      let text = unknown_value_type_text()

      // Act
      let parsed = parse_fixture("unknown.json", text)

      // Assert
      parsed
      |> should
      |> be_error
      |> or_fail_with("Expected the unknown value type to be refused")
    }),
  ])
}
