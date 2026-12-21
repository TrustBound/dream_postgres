//// A JSON document, as PostgreSQL stores it in a `json` or `jsonb` column.
////
//// The type is opaque, so a value of it always holds valid JSON: it is made
//// from a `gleam/json` value, or from a text that parses.

import gleam/dynamic/decode.{type Decoder, dynamic}
import gleam/json.{type DecodeError, parse, to_string}
import gleam/result.{replace}

/// A valid JSON document.
pub opaque type Json {
  Json(text: String)
}

/// The JSON document `null`.
pub const null = Json("null")

/// The document of a `gleam/json` value.
///
/// ### Write and read a JSON document <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/theme_json.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/json.{type Json, deserialize_json, gleam_json_to_json}
/// import gleam/dynamic/decode.{type Decoder, field, success}
/// import gleam/json.{type DecodeError, object} as gleam_json
///
/// pub type Theme {
///   Theme(dark: Bool, font_size: Int)
/// }
///
/// /// The theme as a JSON document, for a `json` or a `jsonb` parameter.
/// pub fn theme_document(theme: Theme) -> Json {
///   object([
///     #("dark", gleam_json.bool(theme.dark)),
///     #("font_size", gleam_json.int(theme.font_size)),
///   ])
///   |> gleam_json_to_json
/// }
///
/// /// The theme of a JSON document that a `json` or a `jsonb` column gave.
/// pub fn theme_from_document(document: Json) -> Result(Theme, DecodeError) {
///   deserialize_json(document, theme_decoder())
/// }
///
/// fn theme_decoder() -> Decoder(Theme) {
///   use dark <- field("dark", decode.bool)
///   use font_size <- field("font_size", decode.int)
///   success(Theme(dark:, font_size:))
/// }
/// ```
pub fn gleam_json_to_json(value: json.Json) -> Json {
  Json(to_string(value))
}

/// The document of a text, if the text is valid JSON.
///
/// ### Validate the JSON text without changing its whitespace <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/preserve_json.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/json.{json_to_string, parse_json}
/// import gleam/json.{type DecodeError} as _
/// import gleam/result.{map}
///
/// /// Validate the JSON text without changing its whitespace.
/// pub fn validate_json_text(text: String) -> Result(String, DecodeError) {
///   parse_json(text) |> map(json_to_string)
/// }
/// ```
pub fn parse_json(text: String) -> Result(Json, DecodeError) {
  parse(text, dynamic)
  |> replace(Json(text))
}

/// The text of a document.
///
/// ### Validate the JSON text without changing its whitespace <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/preserve_json.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/json.{json_to_string, parse_json}
/// import gleam/json.{type DecodeError} as _
/// import gleam/result.{map}
///
/// /// Validate the JSON text without changing its whitespace.
/// pub fn validate_json_text(text: String) -> Result(String, DecodeError) {
///   parse_json(text) |> map(json_to_string)
/// }
/// ```
pub fn json_to_string(value: Json) -> String {
  value.text
}

/// Decodes a document with a `gleam/dynamic/decode` decoder.
///
/// ### Write and read a JSON document <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/theme_json.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/json.{type Json, deserialize_json, gleam_json_to_json}
/// import gleam/dynamic/decode.{type Decoder, field, success}
/// import gleam/json.{type DecodeError, object} as gleam_json
///
/// pub type Theme {
///   Theme(dark: Bool, font_size: Int)
/// }
///
/// /// The theme as a JSON document, for a `json` or a `jsonb` parameter.
/// pub fn theme_document(theme: Theme) -> Json {
///   object([
///     #("dark", gleam_json.bool(theme.dark)),
///     #("font_size", gleam_json.int(theme.font_size)),
///   ])
///   |> gleam_json_to_json
/// }
///
/// /// The theme of a JSON document that a `json` or a `jsonb` column gave.
/// pub fn theme_from_document(document: Json) -> Result(Theme, DecodeError) {
///   deserialize_json(document, theme_decoder())
/// }
///
/// fn theme_decoder() -> Decoder(Theme) {
///   use dark <- field("dark", decode.bool)
///   use font_size <- field("font_size", decode.int)
///   success(Theme(dark:, font_size:))
/// }
/// ```
pub fn deserialize_json(
  value: Json,
  decoder: Decoder(a),
) -> Result(a, DecodeError) {
  parse(value.text, decoder)
}
