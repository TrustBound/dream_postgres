//// The JSON document type.

import dream_postgres/json.{
  deserialize_json, gleam_json_to_json, json_to_string, parse_json,
}
import dream_test/matchers.{be_equal, be_error, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/dynamic/decode
import gleam/json.{UnexpectedEndOfInput, object} as gleam_json
import gleam/result.{map}
import snippets/preserve_json.{validate_json_text}

pub fn tests() -> TestSuite {
  describe("json", [
    it("unchanged JSON spacing", fn() {
      // Act
      let value = validate_json_text("[1, 2]")

      // Assert
      value
      |> should
      |> be_equal(Ok("[1, 2]"))
      |> or_fail_with("Expected unchanged JSON spacing")
    }),
    it("makes a document from a gleam/json value", fn() {
      // Arrange
      let value = object([#("a", gleam_json.int(1))])

      // Act
      let text = gleam_json_to_json(value) |> json_to_string

      // Assert
      text
      |> should
      |> be_equal("{\"a\":1}")
      |> or_fail_with("Expected the text of the value")
    }),
    it("makes a document from valid JSON text", fn() {
      // Act
      let text = parse_json("[1, 2]") |> map(json_to_string)

      // Assert
      text
      |> should
      |> be_ok()
      |> be_equal("[1, 2]")
      |> or_fail_with("Expected the text, unchanged")
    }),
    it("refuses text that is not JSON", fn() {
      // Act
      let refused = parse_json("[1,")

      // Assert
      refused
      |> should
      |> be_error()
      |> be_equal(UnexpectedEndOfInput)
      |> or_fail_with("Expected an error for text that is not JSON")
    }),
    it("decodes a document", fn() {
      // Arrange
      let document = gleam_json_to_json(gleam_json.int(7))

      // Act
      let value = deserialize_json(document, decode.int)

      // Assert
      value
      |> should
      |> be_ok()
      |> be_equal(7)
      |> or_fail_with("Expected 7")
    }),
  ])
}
