//// The keys of a recorder, on requests with cells that are written
//// already, with no database.

import dream_postgres/recorder.{create_sql_and_parameters_key, create_sql_key}

import dream_postgres/codec.{int, nullable}
import dream_postgres/interceptor.{CopyTo, Request, Sql}
import dream_postgres/query.{parameter, query}
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/normalize_inputs.{
  write_numbers, write_secret, write_statement, write_text,
}
import fixtures/type_catalog.{int4}
import gleam/option.{None, Some}
import gleam/result.{map}

/// The key tests, with no database.
pub fn tests() -> TestSuite {
  describe("match", [
    it("sql_and_parameters keys a binary parameter by its type and bytes", fn() {
      // Act
      let actual_value =
        write_statement(query("SELECT $1") |> parameter(int, 1), int4())
        |> map(create_sql_and_parameters_key)

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal("statement\nSELECT $1\n$1 int4 binary 00000001")
      |> or_fail_with("Expected the type and the hex of the cell")
    }),
    it("sql_and_parameters keys a text parameter by its type and bytes", fn() {
      // Act
      let actual_value = write_text() |> map(create_sql_and_parameters_key)

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal("statement\nSELECT $1\n$1 text text 6162")
      |> or_fail_with("Expected the type and the hex of the text cell")
    }),
    it("sql_and_parameters keys a NULL parameter by its type", fn() {
      // Act
      let actual_value =
        write_statement(
          query("SELECT $1") |> parameter(nullable(int), None),
          int4(),
        )
        |> map(create_sql_and_parameters_key)

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal("statement\nSELECT $1\n$1 int4 null")
      |> or_fail_with("Expected the NULL")
    }),
    it("sql_and_parameters keys a secret parameter by its codec only", fn() {
      // Act
      let actual_value = write_secret() |> map(create_sql_and_parameters_key)

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal("statement\nSELECT $1\n$1 secret text")
      |> or_fail_with("Expected the codec of the secret and no value")
    }),
    it("sql_and_parameters keys each written row of a COPY FROM", fn() {
      // Act
      let actual_value =
        write_numbers([Some(1), None]) |> map(create_sql_and_parameters_key)

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal(
        "copy_from\nCOPY \"items\" (\"value\") FROM STDIN (FORMAT binary)\nrow 1 int4 binary 00000001\nrow 2 int4 null",
      )
      |> or_fail_with("Expected a line for each row")
    }),
    it("sql_only keys a statement by its SQL alone", fn() {
      // Act
      let actual_value =
        write_statement(query("SELECT $1") |> parameter(int, 1), int4())
        |> map(create_sql_key)

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal("statement\nSELECT $1")
      |> or_fail_with("Expected the kind and the SQL")
    }),
    it("sql_only keys a `run_sql` call by its kind and SQL", fn() {
      // Act
      let actual_value =
        Request(sql: "SELECT 1", name: None, parameters: [], kind: Sql)
        |> create_sql_key

      // Assert
      actual_value
      |> should
      |> be_equal("sql\nSELECT 1")
      |> or_fail_with("Expected the kind sql")
    }),
    it("sql_only keys a COPY TO by its kind and SQL", fn() {
      // Act
      let actual_value =
        Request(sql: "SELECT 1", name: None, parameters: [], kind: CopyTo)
        |> create_sql_key

      // Assert
      actual_value
      |> should
      |> be_equal("copy_to\nSELECT 1")
      |> or_fail_with("Expected the kind copy_to")
    }),
  ])
}
