//// The codec of `tid`, in PostgreSQL's binary format: the block number
//// (32 bits), then the offset (16 bits).
////
//// This module is internal to Dream Postgres.

import dream_postgres/internal/codec/value_reading.{
  type DecodeIssue, type TypeLookup, create_size_error, is_base,
  serialize_binary_bytes,
}
import dream_postgres/raw.{type Cell, type TypeDescription, Binary}
import dream_postgres/tid.{type Tid, Tid}
import gleam/int.{to_string}
import gleam/result.{try}

pub fn is_tid_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["tid"])
}

pub fn serialize_tid(
  value: Tid,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  let Tid(block:, offset:) = value
  case block >= 0 && block <= 4_294_967_295 && offset >= 0 && offset <= 65_535 {
    True -> Ok(Binary(<<block:size(32), offset:size(16)>>))
    False ->
      Error(
        "("
        <> to_string(block)
        <> ","
        <> to_string(offset)
        <> ") is out of range for tid",
      )
  }
}

pub fn deserialize_tid(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Tid, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  case bytes {
    <<block:size(32), offset:size(16)>> -> Ok(Tid(block:, offset:))
    _ -> Error(create_size_error(description, bytes))
  }
}
