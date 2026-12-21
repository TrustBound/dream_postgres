//// The codecs of `json` and `jsonb`. The binary form of `jsonb` is a version
//// byte, 1, then the text.
////
//// This module is internal to Dream Postgres.

import dream_postgres/internal/codec/value_reading.{
  type DecodeIssue, type TypeLookup, Malformed, create_size_error, is_base,
  parse_utf8_text, serialize_binary_bytes, serialize_utf8_text,
}
import dream_postgres/json.{type Json, json_to_string}
import dream_postgres/raw.{type Cell, type TypeDescription, Binary}
import gleam/bit_array.{from_string}
import gleam/result.{map_error, try}
import gleam/string.{inspect}

pub fn is_json_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["json"])
}

pub fn serialize_json(
  value: Json,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  Ok(Binary(from_string(json_to_string(value))))
}

pub fn deserialize_json(
  value: Cell,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Json, DecodeIssue) {
  use text <- try(parse_utf8_text(value))
  parse_json(text)
}

pub fn is_jsonb_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["jsonb"])
}

// The binary form of jsonb is a version byte, 1, then the text.
pub fn serialize_jsonb(
  value: Json,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  Ok(Binary(<<1, json_to_string(value):utf8>>))
}

pub fn deserialize_jsonb(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Json, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  case bytes {
    <<1, text_bytes:bits>> -> {
      use text <- try(serialize_utf8_text(text_bytes))
      parse_json(text)
    }
    _ -> Error(create_size_error(description, bytes))
  }
}

fn parse_json(text: String) -> Result(Json, DecodeIssue) {
  json.parse_json(text)
  |> map_error(create_json_failure)
}

fn create_json_failure(reason) {
  Malformed("the server sent text that is not JSON (" <> inspect(reason) <> ")")
}
