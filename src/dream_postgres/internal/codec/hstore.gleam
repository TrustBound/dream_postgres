//// The codec of the extension type `hstore`, in its binary format: the
//// number of pairs (32 bits), then each key and value as a length
//// (32 bits, -1 for a NULL value) and its bytes.
////
//// This module is internal to Dream Postgres.

import dream_postgres/internal/codec/codec_type.{type Codec, ReadByType, new}
import dream_postgres/internal/codec/value_reading.{
  type DecodeIssue, type TypeLookup, Malformed, create_size_error, is_base,
  serialize_binary_bytes, serialize_utf8_text,
}
import dream_postgres/internal/driver/message.{BinaryFormat}
import dream_postgres/raw.{type Cell, type TypeDescription, Binary}
import gleam/bit_array.{byte_size, from_string}
import gleam/dict.{type Dict, insert, to_list}
import gleam/list.{fold, length}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}

// A function, not a constant: a constant cannot hold a Dict.
pub fn hstore() -> Codec(Dict(String, Option(String))) {
  new(
    name: "hstore",
    gleam_type: "Dict(String, Option(String))",
    format: BinaryFormat,
    accepts: is_hstore_accepted,
    encode: serialize_hstore,
    decode: deserialize_hstore,
    placeholder: dict.new(),
    reading: ReadByType,
  )
}

fn is_hstore_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["hstore"])
}

fn serialize_hstore(
  value: Dict(String, Option(String)),
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  let pairs = to_list(value)
  let body = fold(pairs, <<>>, append_entry)
  Ok(Binary(<<{ length(pairs) }:size(32), body:bits>>))
}

fn deserialize_hstore(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Dict(String, Option(String)), DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  case bytes {
    <<count:size(32), pairs:bits>> ->
      deserialize_pairs(pairs, count, dict.new())
    _ -> Error(create_size_error(description, bytes))
  }
}

fn deserialize_pairs(
  bytes: BitArray,
  remaining: Int,
  pairs: Dict(String, Option(String)),
) -> Result(Dict(String, Option(String)), DecodeIssue) {
  case remaining, bytes {
    0, <<>> -> Ok(pairs)
    0, _ -> Error(Malformed("the hstore has bytes after its last pair"))
    _,
      <<
        key_length:size(32),
        key:bytes-size(key_length),
        -1:signed-size(32),
        rest:bits,
      >>
    -> deserialize_null_pair(key, rest, remaining, pairs)
    _,
      <<
        key_length:size(32),
        key:bytes-size(key_length),
        value_length:size(32),
        text:bytes-size(value_length),
        rest:bits,
      >>
    -> deserialize_text_pair(key, text, rest, remaining, pairs)
    _, _ -> Error(Malformed("the hstore's pairs are cut short"))
  }
}

fn append_entry(bytes, pair: #(String, Option(String))) {
  let #(key, text) = pair
  let key_bytes = from_string(key)
  let value_bytes = case text {
    Some(present) -> {
      let present_bytes = from_string(present)
      <<
        { byte_size(present_bytes) }:size(32),
        present_bytes:bits,
      >>
    }
    None -> <<-1:size(32)>>
  }
  <<
    bytes:bits,
    { byte_size(key_bytes) }:size(32),
    key_bytes:bits,
    value_bytes:bits,
  >>
}

fn deserialize_null_pair(
  key: BitArray,
  rest: BitArray,
  remaining: Int,
  pairs: Dict(String, Option(String)),
) {
  use key_text <- try(serialize_utf8_text(key))
  deserialize_pairs(rest, remaining - 1, insert(pairs, key_text, None))
}

fn deserialize_text_pair(
  key: BitArray,
  text: BitArray,
  rest: BitArray,
  remaining: Int,
  pairs: Dict(String, Option(String)),
) {
  use key_text <- try(serialize_utf8_text(key))
  use value_text <- try(serialize_utf8_text(text))
  deserialize_pairs(
    rest,
    remaining - 1,
    insert(pairs, key_text, Some(value_text)),
  )
}
