//// The codecs of the types whose binary format is a version byte and then
//// the text of the value: `jsonpath`, and `ltree`, `lquery` and
//// `ltxtquery` of the ltree extension. Each of them has only the version 1.
////
//// This module is internal to Dream Postgres.

import dream_postgres/internal/codec/value_reading.{
  type DecodeIssue, type TypeLookup, Malformed, binary_bytes, is_base,
  utf8_bytes,
}
import dream_postgres/raw.{type Cell, type TypeDescription, Binary}
import gleam/result

pub fn accepts_json_path(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["jsonpath"])
}

pub fn accepts_label_path(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["ltree"])
}

pub fn accepts_label_path_query(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["lquery"])
}

pub fn accepts_label_path_text_query(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["ltxtquery"])
}

pub fn encode_versioned_text(
  value: String,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  Ok(Binary(<<1, value:utf8>>))
}

pub fn decode_versioned_text(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(String, DecodeIssue) {
  use bytes <- result.try(binary_bytes(value))
  case bytes {
    <<1, text:bytes>> -> utf8_bytes(text)
    _ ->
      Error(Malformed(
        "the " <> description.name <> " value does not start with version 1",
      ))
  }
}
