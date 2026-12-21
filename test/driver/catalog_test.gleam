//// Test catalog lifetime, type resolution and PostgreSQL errors with
//// public queries on isolated pools. Loads are counted on the wire.

import dream_postgres/error.{CatalogProcessDown}
import dream_postgres/raw.{Base, Enum, TypeDescription}
import dream_postgres/sql_state.{DivisionByZero, InFailedSqlTransaction}
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite, group}
import dream_test/unit.{describe, it}
import driver/live_catalog_test
import driver/live_race_test
import fixtures/catalog_race.{
  Absent, BuiltIns, Found, Integer, Missing, StringValue, UserType, Weather,
  absent_id, read_after, read_failures, read_in_new_pool, read_loads,
}
import fixtures/catalog_restart.{restart_catalog}
import gleam/int.{to_string}
import gleam/option.{Some}
import gleam/result
import matchers/be_equal_parts.{be_equal_parts}

const number = Found(TypeDescription(23, "pg_catalog", "int4", Base))

/// Check shared types, private types, transaction failures and supervision.
pub fn tests() -> TestSuite {
  group("dream_postgres/internal/driver/catalog", [
    live_catalog_test.tests(),
    load_tests(),
    live_race_test.tests(),
    transaction_tests(),
    supervisor_tests(),
  ])
}

fn load_tests() {
  describe("with a catalog of its own", [
    it("loads one time for an unknown type, then gives UnknownType", fn() {
      // Act
      let result = read_after(Integer, Absent)

      // Assert
      result
      |> should
      |> be_ok()
      |> be_equal(#(number, Missing(absent_id), [BuiltIns, UserType]))
      |> or_fail_with("Expected one miss after a built-in read")
    }),
    it("finds a type that was made after the last load", fn() {
      // Act
      let result = read_enum(Integer)

      // Assert
      result
      |> should
      |> be_ok()
      |> be_equal(#(Enum(["sunny", "rainy"]), [BuiltIns, UserType]))
      |> or_fail_with("Expected the new enum and exactly one new load")
    }),
    it("finds a second user type on the same connection", fn() {
      // Act
      let result = read_enum(Absent)

      // Assert
      result
      |> should
      |> be_ok()
      |> be_equal(#(Enum(["sunny", "rainy"]), [UserType, UserType]))
      |> or_fail_with("Expected the new enum and exactly one new load")
    }),
    it("describes a known type from the first load", fn() {
      // Act
      let result = read_after(Integer, StringValue)

      // Assert
      result
      |> should
      |> be_ok()
      |> be_equal(
        #(number, Found(TypeDescription(25, "pg_catalog", "text", Base)), [
          BuiltIns,
        ]),
      )
      |> or_fail_with("Expected a single built-in load")
    }),
    it("starts each catalog empty even after a private type was loaded", fn() {
      // Act
      let result = read_in_new_pool()

      // Assert
      result
      |> should
      |> be_ok
      |> be_equal_parts
      |> or_fail_with("Expected the new pool to reject the old OID")
    }),
    it("starts one load for each lookup that does not find its type", fn() {
      // Act
      let result = read_loads()

      // Assert
      result
      |> should
      |> be_ok()
      |> be_equal(#(Missing(absent_id), [BuiltIns, UserType]))
      |> or_fail_with("Expected the two loads in order")
    }),
  ])
}

fn read_enum(first) {
  case read_after(first, Weather) {
    Ok(#(_, Found(item), loads)) -> Ok(#(item.kind, loads))
    Ok(#(_, Missing(id), _)) -> Error("No enum for " <> to_string(id))
    Error(message) -> Error(message)
  }
}

fn transaction_tests() {
  describe("failed loads", [
    it(
      "gives the server error when the load fails in a failed transaction",
      fn() {
        // Act
        let result = read_failures()

        // Assert
        result
        |> should
        |> be_ok()
        |> be_equal(
          #(#(Some(DivisionByZero), Some(InFailedSqlTransaction)), [BuiltIns]),
        )
        |> or_fail_with(
          "Expected SQLSTATE 25P02 on the catalog lookup after 22012",
        )
      },
    ),
    it("refuses the statement that fails the transaction", fn() {
      // Act
      let result = read_failures() |> result.map(fn(pair) { pair.0.0 })

      // Assert
      result
      |> should
      |> be_ok()
      |> be_equal(Some(DivisionByZero))
      |> or_fail_with("Expected SQLSTATE 22012 from the division")
    }),
  ])
}

fn supervisor_tests() {
  describe("pool supervision", [
    it("gives CatalogProcessDown after the catalog stopped", fn() {
      // Act
      let result = restart_catalog() |> result.map(fn(pair) { pair.0 })

      // Assert
      result
      |> should
      |> be_ok()
      |> be_equal(CatalogProcessDown)
      |> or_fail_with("Expected the interrupted query to lose its catalog")
    }),
    it("starts as a child of a supervisor", fn() {
      // Act
      let result = restart_catalog()

      // Assert
      result
      |> should
      |> be_ok()
      |> be_equal(#(CatalogProcessDown, 42))
      |> or_fail_with("Expected a fresh catalog to load on the replacement")
    }),
  ])
}
