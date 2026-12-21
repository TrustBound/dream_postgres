//// The value cases of the pgo fork that the other codec tests do not hold,
//// against the exact bytes of PostgreSQL's binary formats. CODEC_PARITY.md
//// maps each value case of the fork to its test.

import dream_postgres/codec.{
  type Codec, array, box, circle, custom, field, int, line, line_segment, path,
  polygon,
}
import dream_postgres/error.{ValueOutOfRange}
import dream_postgres/geometry.{type Point}
import dream_postgres/range.{Inclusive, Range, Unbounded}
import dream_postgres/raw.{Binary}
import dream_postgres/row.{column, composite, row}
import dream_test/matchers.{
  be_equal, be_error, be_false, be_ok, be_true, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/float_bytes.{
  float8_values, negative_infinity, not_a_number, positive_infinity,
}
import fixtures/type_catalog.{base_with_id, numeric_range, point_array, pseudo}
import matchers/accept_type.{accept_type}
import matchers/decode_as.{decode_as}
import matchers/encode_as.{encode_as}

pub fn tests() -> TestSuite {
  describe("codec parity with the pgo fork", [
    group("geometric values that are not finite", [
      it("gives OutOfRange for a point at Infinity", fn() {
        // Arrange
        let cell = Binary(<<float8_values([1.0]):bits, positive_infinity:bits>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(codec.point, type_catalog.point())

        // Assert
        actual_value
        |> be_error()
        |> be_equal(ValueOutOfRange(1, "value", "Infinity"))
        |> or_fail_with("Expected a point with y at Infinity to be refused")
      }),
      it("gives OutOfRange for a point at -Infinity", fn() {
        // Arrange
        let cell = Binary(<<negative_infinity:bits, float8_values([1.0]):bits>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(codec.point, type_catalog.point())

        // Assert
        actual_value
        |> be_error()
        |> be_equal(ValueOutOfRange(1, "value", "-Infinity"))
        |> or_fail_with("Expected a point with x at -Infinity to be refused")
      }),
      it("gives OutOfRange for a line with a NaN part", fn() {
        // Arrange
        let cell =
          Binary(<<float8_values([1.0, -1.0]):bits, not_a_number:bits>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(line, base_with_id(628, "line"))

        // Assert
        actual_value
        |> be_error()
        |> be_equal(ValueOutOfRange(1, "value", "NaN"))
        |> or_fail_with("Expected a line with a NaN constant to be refused")
      }),
      it("gives OutOfRange for a line segment with a NaN coordinate", fn() {
        // Arrange
        let cell =
          Binary(<<float8_values([0.0, 0.0, 1.0]):bits, not_a_number:bits>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(line_segment, base_with_id(601, "lseg"))

        // Assert
        actual_value
        |> be_error()
        |> be_equal(ValueOutOfRange(1, "value", "NaN"))
        |> or_fail_with("Expected a line segment with a NaN y to be refused")
      }),
      it("gives OutOfRange for a box with a NaN coordinate", fn() {
        // Arrange
        let cell =
          Binary(<<not_a_number:bits, float8_values([3.0, 0.0, 1.0]):bits>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(box, base_with_id(603, "box"))

        // Assert
        actual_value
        |> be_error()
        |> be_equal(ValueOutOfRange(1, "value", "NaN"))
        |> or_fail_with("Expected a box with a NaN x to be refused")
      }),
      it("gives OutOfRange for a path with a NaN coordinate", fn() {
        // Arrange
        let cell =
          Binary(<<
            1,
            2:size(32),
            float8_values([0.0, 0.0, 1.0]):bits,
            not_a_number:bits,
          >>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(path, base_with_id(602, "path"))

        // Assert
        actual_value
        |> be_error()
        |> be_equal(ValueOutOfRange(1, "value", "NaN"))
        |> or_fail_with("Expected a path with a NaN y to be refused")
      }),
      it("gives OutOfRange for a polygon with a vertex at Infinity", fn() {
        // Arrange
        let cell =
          Binary(<<
            2:size(32),
            float8_values([0.0, 0.0]):bits,
            positive_infinity:bits,
            float8_values([1.0]):bits,
          >>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(polygon, base_with_id(604, "polygon"))

        // Assert
        actual_value
        |> be_error()
        |> be_equal(ValueOutOfRange(1, "value", "Infinity"))
        |> or_fail_with("Expected a polygon with x at Infinity to be refused")
      }),
      it("gives OutOfRange for a circle of radius Infinity", fn() {
        // Arrange
        let cell =
          Binary(<<float8_values([0.0, 0.0]):bits, positive_infinity:bits>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(circle, base_with_id(718, "circle"))

        // Assert
        actual_value
        |> be_error()
        |> be_equal(ValueOutOfRange(1, "value", "Infinity"))
        |> or_fail_with("Expected a circle of radius Infinity to be refused")
      }),
      it("gives OutOfRange for a point array with a NaN coordinate", fn() {
        // Arrange
        let points: Codec(List(Point)) = array(codec.point)
        let cell =
          Binary(<<
            1:size(32),
            0:size(32),
            600:size(32),
            1:size(32),
            1:size(32),
            16:size(32),
            not_a_number:bits,
            float8_values([0.0]):bits,
          >>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(points, point_array())

        // Assert
        actual_value
        |> be_error()
        |> be_equal(ValueOutOfRange(1, "value", "NaN"))
        |> or_fail_with("Expected a point array with a NaN x to be refused")
      }),
    ]),
    group("numeric values", [
      it("reads a negative zero with no digits as 0", fn() {
        // Arrange
        let cell = Binary(<<0:16, 0:16, 0x4000:16, 0:16>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("0")
        |> or_fail_with("Expected a negative zero to read as 0")
      }),
      it("refuses a numrange bound that is not a numeric value", fn() {
        // Arrange
        let bounds = Range(Inclusive("abc"), Unbounded)

        // Act
        let actual_value =
          bounds
          |> should
          |> encode_as(codec.range(codec.numeric), numeric_range())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"abc\" is not a numeric value")
        |> or_fail_with("Expected the bound abc to be refused")
      }),
    ]),
    group("types with no built-in codec", [
      it("int does not take aclitem", fn() {
        // Arrange
        let subject = int

        // Act
        let actual_value =
          subject
          |> should
          |> accept_type(base_with_id(1033, "aclitem"))

        // Assert
        actual_value
        |> be_false()
        |> or_fail_with("Expected int to refuse aclitem")
      }),
      it("text does not take pg_node_tree", fn() {
        // Arrange
        let subject = codec.text

        // Act
        let actual_value =
          subject
          |> should
          |> accept_type(base_with_id(194, "pg_node_tree"))

        // Assert
        actual_value
        |> be_false()
        |> or_fail_with("Expected text to refuse pg_node_tree")
      }),
      it("a custom codec takes pg_node_tree", fn() {
        // Arrange
        let subject =
          custom(
            type_name: "pg_node_tree",
            to_text: fn(text) { text },
            from_text: Ok,
            placeholder: "",
          )

        // Act
        let actual_value =
          subject
          |> should
          |> accept_type(base_with_id(194, "pg_node_tree"))

        // Assert
        actual_value
        |> be_true()
        |> or_fail_with("Expected a custom pg_node_tree codec to take it")
      }),
      it("an array does not take anyarray", fn() {
        // Arrange
        let subject = array(int)

        // Act
        let actual_value =
          subject
          |> should
          |> accept_type(pseudo(2277, "anyarray"))

        // Assert
        actual_value
        |> be_false()
        |> or_fail_with("Expected an array of int to refuse anyarray")
      }),
      it("a composite does not take the anonymous record", fn() {
        // Arrange
        let subject =
          composite(
            "record",
            read: {
              use first <- column(int)
              row(first)
            },
            write: fn(first) { [field(int, first)] },
            placeholder: 0,
          )

        // Act
        let actual_value =
          subject
          |> should
          |> accept_type(pseudo(2249, "record"))

        // Assert
        actual_value
        |> be_false()
        |> or_fail_with("Expected a composite codec to refuse record")
      }),
    ]),
  ])
}
