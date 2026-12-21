//// The codecs of `json` and `jsonb`. The binary form of `jsonb` is a version
//// byte, 1, then the text.
////
//// This module is internal to Dream Postgres.

import dream_postgres/internal/codec/value_reading.{
  type DecodeIssue, type TypeLookup, Malformed, binary_bytes, is_base,
  utf8_bytes, utf8_text, wrong_size,
}
import dream_postgres/json.{type Json, json_to_string}
import dream_postgres/raw.{type Cell, type TypeDescription, Binary}
import gleam/bit_array.{from_string}
import gleam/result.{replace_error, try}

pub fn accepts_json(description: TypeDescription, _lookup: TypeLookup) -> Bool {
  is_base(description, ["json"])
}

pub fn encode_json(
  value: Json,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  Ok(Binary(from_string(json_to_string(value))))
}

pub fn decode_json(
  value: Cell,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Json, DecodeIssue) {
  use text <- try(utf8_text(value))
  parse_json(text)
}

pub fn accepts_jsonb(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["jsonb"])
}

// The binary form of jsonb is a version byte, 1, then the text.
pub fn encode_jsonb(
  value: Json,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  Ok(Binary(<<1, json_to_string(value):utf8>>))
}

pub fn decode_jsonb(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Json, DecodeIssue) {
  use bytes <- try(binary_bytes(value))
  case bytes {
    <<1, text_bytes:bits>> -> {
      use text <- try(utf8_bytes(text_bytes))
      parse_json(text)
    }
    _ -> Error(wrong_size(description, bytes))
  }
}

fn parse_json(text: String) -> Result(Json, DecodeIssue) {
  json.parse_json(text)
  |> replace_error(Malformed("the server sent text that is not JSON"))
}
