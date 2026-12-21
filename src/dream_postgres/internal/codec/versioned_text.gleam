//// The codecs of the types whose binary format is a version byte and then
//// the text of the value: `jsonpath`, and `ltree`, `lquery` and
//// `ltxtquery` of the ltree extension. Each of them has only the version 1.
////
//// This module is internal to Dream Postgres.

import dream_postgres/internal/codec/value_reading.{
  type DecodeIssue, type TypeLookup, Malformed, is_base, serialize_binary_bytes,
  serialize_utf8_text,
}
import dream_postgres/raw.{type Cell, type TypeDescription, Binary}
import gleam/result.{try}

pub fn is_json_path_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["jsonpath"])
}

pub fn is_label_path_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["ltree"])
}

pub fn is_label_path_query_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["lquery"])
}

pub fn is_label_path_text_query_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["ltxtquery"])
}

pub fn serialize_versioned_text(
  value: String,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  Ok(Binary(<<1, value:utf8>>))
}

pub fn deserialize_versioned_text(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(String, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  case bytes {
    <<1, text:bytes>> -> serialize_utf8_text(text)
    _ ->
      Error(Malformed(
        "the " <> description.name <> " value does not start with version 1",
      ))
  }
}
