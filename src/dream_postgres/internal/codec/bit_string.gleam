//// The codec of `bit` and `varbit`, in PostgreSQL's binary format: the
//// number of bits (32 bits), then the bits, padded with zeros to whole bytes.
////
//// This module is internal to Dream Postgres.

import dream_postgres/internal/codec/value_reading.{
  type DecodeIssue, type TypeLookup, Malformed, create_size_error, is_base,
  serialize_binary_bytes,
}
import dream_postgres/raw.{type Cell, type TypeDescription, Binary}
import gleam/bit_array.{bit_size}
import gleam/result.{try}

pub fn is_bit_string_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["bit", "varbit"])
}

pub fn serialize_bit_string(
  value: BitArray,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  let length = bit_size(value)
  let padding = { 8 - length % 8 } % 8
  Ok(Binary(<<length:size(32), value:bits, 0:size(padding)>>))
}

pub fn deserialize_bit_string(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(BitArray, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  case bytes {
    <<length:size(32), rest:bits>> -> parse_bit_string(rest, length)
    _ -> Error(create_size_error(description, bytes))
  }
}

fn parse_bit_string(
  rest: BitArray,
  length: Int,
) -> Result(BitArray, DecodeIssue) {
  case rest {
    <<bits:bits-size(length), _padding:bits>> -> Ok(bits)
    _ -> Error(Malformed("the bit string is shorter than its length"))
  }
}
