//// The codecs of the plain types: `int`, `float`, `bool`, `text`, `bytea`,
//// `uuid`, `money`, `log_sequence_number`, `transaction_id` and `xml`.
//// Each reads and writes PostgreSQL's binary format.
////
//// This module is internal to Dream Postgres.

import dream_postgres/internal/codec/value_reading.{
  type DecodeIssue, type TypeLookup, OutOfRange, create_size_error, is_base,
  parse_special_float, parse_utf8_text, serialize_binary_bytes,
}
import dream_postgres/raw.{type Cell, type TypeDescription, Binary}
import dream_uuid.{type Uuid, from_bit_array, to_bit_array}
import gleam/bit_array.{from_string}
import gleam/float
import gleam/int
import gleam/result.{replace, replace_error, try}

// The largest finite float4.
const largest_float4 = 3.4028234663852886e38

// --- int -----------------------------------------------------------------------

pub fn is_int_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["int2", "int4", "int8", "oid"])
}

pub fn serialize_int(
  value: Int,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  case description.name {
    "int2" ->
      validate_range(value, -32_768, 32_767, "int2")
      |> replace(Binary(<<value:size(16)>>))
    "int4" ->
      validate_range(value, -2_147_483_648, 2_147_483_647, "int4")
      |> replace(Binary(<<value:size(32)>>))
    "oid" ->
      validate_range(value, 0, 4_294_967_295, "oid")
      |> replace(Binary(<<value:size(32)>>))
    _ ->
      validate_range(
        value,
        -9_223_372_036_854_775_808,
        9_223_372_036_854_775_807,
        "int8",
      )
      |> replace(Binary(<<value:size(64)>>))
  }
}

pub fn deserialize_int(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Int, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  deserialize_int_bytes(description, bytes)
}

// --- money ---------------------------------------------------------------------

pub fn is_money_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["money"])
}

pub fn serialize_money(
  value: Int,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  validate_range(
    value,
    -9_223_372_036_854_775_808,
    9_223_372_036_854_775_807,
    "money",
  )
  |> replace(Binary(<<value:size(64)>>))
}

pub fn deserialize_money(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Int, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  case bytes {
    <<number:signed-size(64)>> -> Ok(number)
    _ -> Error(create_size_error(description, bytes))
  }
}

// --- log_sequence_number and transaction_id ------------------------------------

pub fn is_log_sequence_number_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["pg_lsn"])
}

pub fn is_transaction_id_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["xid8"])
}

/// Writes a `pg_lsn` or an `xid8`: 64 bits with no sign.
pub fn serialize_unsigned_int8(
  value: Int,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  validate_range(value, 0, 18_446_744_073_709_551_615, description.name)
  |> replace(Binary(<<value:size(64)>>))
}

/// Reads a `pg_lsn` or an `xid8`: 64 bits with no sign.
pub fn deserialize_unsigned_int8(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Int, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  case bytes {
    <<number:unsigned-size(64)>> -> Ok(number)
    _ -> Error(create_size_error(description, bytes))
  }
}

// --- float ---------------------------------------------------------------------

pub fn is_float_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["float4", "float8"])
}

pub fn serialize_float(
  value: Float,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  case description.name {
    "float4" -> serialize_float4(value)
    _ -> Ok(Binary(<<value:float-size(64)>>))
  }
}

pub fn deserialize_float(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Float, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  deserialize_float_bytes(bytes, description)
}

// --- bool ----------------------------------------------------------------------

pub fn is_bool_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["bool"])
}

pub fn serialize_bool(
  value: Bool,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  case value {
    True -> Ok(Binary(<<1>>))
    False -> Ok(Binary(<<0>>))
  }
}

pub fn deserialize_bool(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Bool, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  deserialize_bool_bytes(bytes, description)
}

// --- text ----------------------------------------------------------------------

pub fn is_text_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["text", "varchar", "bpchar", "char", "name", "citext"])
}

pub fn serialize_text(
  value: String,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  Ok(Binary(from_string(value)))
}

pub fn deserialize_text(
  value: Cell,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(String, DecodeIssue) {
  parse_utf8_text(value)
}

// --- xml -----------------------------------------------------------------------

/// `xml` is its text in the binary format, so the codec writes and reads
/// it with `encode_text` and `decode_text`.
pub fn is_xml_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["xml"])
}

// --- bytea ---------------------------------------------------------------------

pub fn is_bytea_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["bytea"])
}

pub fn serialize_bytea(
  value: BitArray,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  Ok(Binary(value))
}

pub fn deserialize_bytea(
  value: Cell,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(BitArray, DecodeIssue) {
  serialize_binary_bytes(value)
}

// --- uuid ----------------------------------------------------------------------

pub fn is_uuid_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["uuid"])
}

pub fn serialize_uuid(
  value: Uuid,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  Ok(Binary(to_bit_array(value)))
}

pub fn deserialize_uuid(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Uuid, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  from_bit_array(bytes)
  |> replace_error(create_size_error(description, bytes))
}

fn validate_range(
  value: Int,
  lowest: Int,
  highest: Int,
  type_name: String,
) -> Result(Nil, String) {
  case is_in_range(value, lowest, highest) {
    True -> Ok(Nil)
    False -> Error(int.to_string(value) <> " is out of range for " <> type_name)
  }
}

fn serialize_float4(value: Float) -> Result(Cell, String) {
  case is_float4_overflow(value) {
    True -> Error(float.to_string(value) <> " is out of range for float4")
    False -> Ok(Binary(<<value:float-size(32)>>))
  }
}

fn deserialize_int_bytes(description: TypeDescription, bytes: BitArray) {
  case description.name, bytes {
    "oid", <<number:unsigned-size(32)>> -> Ok(number)
    _, <<number:signed-size(16)>> -> Ok(number)
    _, <<number:signed-size(32)>> -> Ok(number)
    _, <<number:signed-size(64)>> -> Ok(number)
    _, _ -> Error(create_size_error(description, bytes))
  }
}

fn deserialize_float_bytes(bytes: BitArray, description: TypeDescription) {
  case bytes {
    <<number:float-size(32)>> -> Ok(number)
    <<number:float-size(64)>> -> Ok(number)
    <<sign:size(1), 255:size(8), fraction:size(23)>> ->
      Error(OutOfRange(parse_special_float(sign, fraction)))
    <<sign:size(1), 2047:size(11), fraction:size(52)>> ->
      Error(OutOfRange(parse_special_float(sign, fraction)))
    _ -> Error(create_size_error(description, bytes))
  }
}

fn deserialize_bool_bytes(bytes: BitArray, description: TypeDescription) {
  case bytes {
    <<1>> -> Ok(True)
    <<0>> -> Ok(False)
    _ -> Error(create_size_error(description, bytes))
  }
}

fn is_in_range(value: Int, lowest: Int, highest: Int) -> Bool {
  value >= lowest && value <= highest
}

fn is_float4_overflow(value: Float) -> Bool {
  value >. largest_float4 || value <. 0.0 -. largest_float4
}
