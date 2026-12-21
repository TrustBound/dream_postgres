//// A table gives back the name and the schema it was made with.

import dream_postgres/table.{
  create_table_in_schema, get_table_name, get_table_schema, table,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/option.{None, Some}

pub fn tests() -> TestSuite {
  describe("what a table gives back", [
    it("a table gives back its name", fn() {
      // Act
      let actual_value =
        table("users")
        |> get_table_name

      // Assert
      actual_value
      |> should
      |> be_equal("users")
      |> or_fail_with("Expected the name users")
    }),
    it("a table in a schema gives back its name without the schema", fn() {
      // Act
      let actual_value =
        create_table_in_schema("billing", "invoices")
        |> get_table_name

      // Assert
      actual_value
      |> should
      |> be_equal("invoices")
      |> or_fail_with("Expected the name invoices")
    }),
    it("a table in a schema gives back its schema", fn() {
      // Act
      let actual_value =
        create_table_in_schema("billing", "invoices")
        |> get_table_schema

      // Assert
      actual_value
      |> should
      |> be_equal(Some("billing"))
      |> or_fail_with("Expected the schema billing")
    }),
    it("a table found through the search path has no schema", fn() {
      // Act
      let actual_value =
        table("users")
        |> get_table_schema

      // Assert
      actual_value
      |> should
      |> be_equal(None)
      |> or_fail_with("Expected no schema")
    }),
  ])
}
