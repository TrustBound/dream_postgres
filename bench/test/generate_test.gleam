//// Proves the seeded generation: the same seed gives the same values.

import bench/fixture.{parse_fixture}
import bench/generate.{generate_value}
import bench/parameter_type.{
  ArrayType, BigIntegerType, BooleanType, DateType, EnumType, InetType,
  JsonbType, NumericType, TextType, TimestampType, UuidType,
}
import bench/random.{new}
import bench/workload.{TextValue}
import bench/workload_maker.{fill_parameters, make_workload}
import dream_test/matchers.{be_equal, not_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/recorded_queries.{recorded_file_text, statement_shapes}
import gleam/pair.{first}
import gleam/result.{map}
import matchers/extract_filled_parameters.{extract_filled_parameters}
import matchers/extract_uuid_version.{extract_uuid_version}
import matchers/extract_values.{extract_values}

/// The types of the generation tests: one of each kind.
const every_kind = [
  BooleanType,
  BigIntegerType,
  NumericType,
  TextType,
  UuidType,
  JsonbType,
  DateType,
  TimestampType,
  InetType,
]

/// The tests of the seeded generation.
pub fn tests() -> TestSuite {
  describe("generating values from a seed", [
    it("gives the same values for the same seed", fn() {
      // Arrange
      let #(first_parameters, _random) =
        fill_parameters([ArrayType(TextType), ..every_kind], [], new(42))

      // Act
      let again =
        fill_parameters([ArrayType(TextType), ..every_kind], [], new(42))

      // Assert
      again
      |> should
      |> extract_filled_parameters
      |> be_equal(first_parameters)
      |> or_fail_with("Expected seed 42 to give the same values again")
    }),
    it("gives other values for another seed", fn() {
      // Arrange
      let #(first_parameters, _random) =
        fill_parameters(every_kind, [], new(42))

      // Act
      let other = fill_parameters(every_kind, [], new(43))

      // Assert
      other
      |> should
      |> extract_filled_parameters
      |> not_equal(first_parameters)
      |> or_fail_with("Expected seed 43 to give other values")
    }),
    it("makes the same workload from the same seed", fn() {
      // Arrange
      let fixtures = parse_fixture("users.json", recorded_file_text())
      let first_workload =
        map(fixtures, fn(fixture) {
          make_workload([fixture], statement_shapes(), 99, "db")
        })

      // Act
      let again =
        map(fixtures, fn(fixture) {
          make_workload([fixture], statement_shapes(), 99, "db")
        })

      // Assert
      again
      |> should
      |> be_equal(first_workload)
      |> or_fail_with("Expected seed 99 to make the same workload again")
    }),
    it("makes a version 4 UUID", fn() {
      // Arrange
      let random = new(7)

      // Act
      let value = generate_value(UuidType, random) |> first

      // Assert
      value
      |> should
      |> extract_uuid_version
      |> be_equal(4)
      |> or_fail_with("Expected the version bits 0100")
    }),
    it("picks an enum value from the enum's labels", fn() {
      // Arrange
      let role = EnumType("role", "owner", [])

      // Act
      let filled = fill_parameters([role], [], new(5))

      // Assert
      filled
      |> should
      |> extract_filled_parameters
      |> extract_values
      |> be_equal([TextValue("owner")])
      |> or_fail_with("Expected the only label of the enum")
    }),
  ])
}
