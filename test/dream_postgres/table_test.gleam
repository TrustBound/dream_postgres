//// A table gives back the name and the schema it was made with.

import dream_postgres/table.{
  get_table_name, get_table_schema, table, table_in_schema,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit
import gleam/option.{None, Some}

pub fn tests() -> TestSuite {
  unit.describe("what a table gives back", [
    unit.it("a table gives back its name", fn() {
      // Act and assert
      table("users")
      |> get_table_name
      |> should
      |> be_equal("users")
      |> or_fail_with("Expected the name users")
    }),
    unit.it("a table in a schema gives back its name without the schema", fn() {
      // Act and assert
      table_in_schema("billing", "invoices")
      |> get_table_name
      |> should
      |> be_equal("invoices")
      |> or_fail_with("Expected the name invoices")
    }),
    unit.it("a table in a schema gives back its schema", fn() {
      // Act and assert
      table_in_schema("billing", "invoices")
      |> get_table_schema
      |> should
      |> be_equal(Some("billing"))
      |> or_fail_with("Expected the schema billing")
    }),
    unit.it("a table found through the search path has no schema", fn() {
      // Act and assert
      table("users")
      |> get_table_schema
      |> should
      |> be_equal(None)
      |> or_fail_with("Expected no schema")
    }),
  ])
}
