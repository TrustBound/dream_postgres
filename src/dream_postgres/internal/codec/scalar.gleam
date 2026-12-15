//// The codecs of the plain types: `int`, `float`, `bool`, `text`, `bytea`,
//// `uuid`, `money`, `log_sequence_number`, `transaction_id` and `xml`.
//// Each reads and writes PostgreSQL's binary format.
////
//// This module is internal to Dream Postgres.

import dream_postgres/internal/codec/value_reading.{
  type DecodeIssue, type TypeLookup, OutOfRange, binary_bytes, is_base,
  special_float, utf8_text, wrong_size,
}
import dream_postgres/raw.{type Cell, type TypeDescription, Binary}
import dream_uuid.{type Uuid}
import gleam/bit_array
import gleam/float
import gleam/int
import gleam/result

// --- int -----------------------------------------------------------------------

pub fn accepts_int(description: TypeDescription, _lookup: TypeLookup) -> Bool {
  is_base(description, ["int2", "int4", "int8", "oid"])
}

pub fn encode_int(
  value: Int,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  case description.name {
    "int2" ->
      in_range(value, -32_768, 32_767, "int2")
      |> result.replace(Binary(<<value:size(16)>>))
    "int4" ->
      in_range(value, -2_147_483_648, 2_147_483_647, "int4")
      |> result.replace(Binary(<<value:size(32)>>))
    "oid" ->
      in_range(value, 0, 4_294_967_295, "oid")
      |> result.replace(Binary(<<value:size(32)>>))
    _ ->
      in_range(
        value,
        -9_223_372_036_854_775_808,
        9_223_372_036_854_775_807,
        "int8",
      )
      |> result.replace(Binary(<<value:size(64)>>))
  }
}

fn in_range(
  value: Int,
  lowest: Int,
  highest: Int,
  type_name: String,
) -> Result(Nil, String) {
  case value >= lowest && value <= highest {
    True -> Ok(Nil)
    False -> Error(int.to_string(value) <> " is out of range for " <> type_name)
  }
}

pub fn decode_int(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Int, DecodeIssue) {
  use bytes <- result.try(binary_bytes(value))
  case description.name, bytes {
    "oid", <<number:unsigned-size(32)>> -> Ok(number)
    _, <<number:signed-size(16)>> -> Ok(number)
    _, <<number:signed-size(32)>> -> Ok(number)
    _, <<number:signed-size(64)>> -> Ok(number)
    _, _ -> Error(wrong_size(description, bytes))
  }
}

// --- money ---------------------------------------------------------------------

pub fn accepts_money(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["money"])
}

pub fn encode_money(
  value: Int,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  in_range(
    value,
    -9_223_372_036_854_775_808,
    9_223_372_036_854_775_807,
    "money",
  )
  |> result.replace(Binary(<<value:size(64)>>))
}

pub fn decode_money(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Int, DecodeIssue) {
  use bytes <- result.try(binary_bytes(value))
  case bytes {
    <<number:signed-size(64)>> -> Ok(number)
    _ -> Error(wrong_size(description, bytes))
  }
}

// --- log_sequence_number and transaction_id ------------------------------------

pub fn accepts_log_sequence_number(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["pg_lsn"])
}

pub fn accepts_transaction_id(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["xid8"])
}

/// Writes a `pg_lsn` or an `xid8`: 64 bits with no sign.
pub fn encode_unsigned_int8(
  value: Int,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  in_range(value, 0, 18_446_744_073_709_551_615, description.name)
  |> result.replace(Binary(<<value:size(64)>>))
}

/// Reads a `pg_lsn` or an `xid8`: 64 bits with no sign.
pub fn decode_unsigned_int8(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Int, DecodeIssue) {
  use bytes <- result.try(binary_bytes(value))
  case bytes {
    <<number:unsigned-size(64)>> -> Ok(number)
    _ -> Error(wrong_size(description, bytes))
  }
}

// --- float ---------------------------------------------------------------------

pub fn accepts_float(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["float4", "float8"])
}

pub fn encode_float(
  value: Float,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  case description.name {
    "float4" -> encode_float4(value)
    _ -> Ok(Binary(<<value:float-size(64)>>))
  }
}

fn encode_float4(value: Float) -> Result(Cell, String) {
  case value >. largest_float4 || value <. 0.0 -. largest_float4 {
    True -> Error(float.to_string(value) <> " is out of range for float4")
    False -> Ok(Binary(<<value:float-size(32)>>))
  }
}

pub fn decode_float(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Float, DecodeIssue) {
  use bytes <- result.try(binary_bytes(value))
  case bytes {
    <<number:float-size(32)>> -> Ok(number)
    <<number:float-size(64)>> -> Ok(number)
    <<sign:size(1), 255:size(8), fraction:size(23)>> ->
      Error(OutOfRange(special_float(sign, fraction)))
    <<sign:size(1), 2047:size(11), fraction:size(52)>> ->
      Error(OutOfRange(special_float(sign, fraction)))
    _ -> Error(wrong_size(description, bytes))
  }
}

// The largest finite float4.
const largest_float4 = 3.4028234663852886e38

// --- bool ----------------------------------------------------------------------

pub fn accepts_bool(description: TypeDescription, _lookup: TypeLookup) -> Bool {
  is_base(description, ["bool"])
}

pub fn encode_bool(
  value: Bool,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  case value {
    True -> Ok(Binary(<<1>>))
    False -> Ok(Binary(<<0>>))
  }
}

pub fn decode_bool(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Bool, DecodeIssue) {
  use bytes <- result.try(binary_bytes(value))
  case bytes {
    <<1>> -> Ok(True)
    <<0>> -> Ok(False)
    _ -> Error(wrong_size(description, bytes))
  }
}

// --- text ----------------------------------------------------------------------

pub fn accepts_text(description: TypeDescription, _lookup: TypeLookup) -> Bool {
  is_base(description, ["text", "varchar", "bpchar", "char", "name", "citext"])
}

pub fn encode_text(
  value: String,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  Ok(Binary(bit_array.from_string(value)))
}

pub fn decode_text(
  value: Cell,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(String, DecodeIssue) {
  utf8_text(value)
}

// --- xml -----------------------------------------------------------------------

/// `xml` is its text in the binary format, so the codec writes and reads
/// it with `encode_text` and `decode_text`.
pub fn accepts_xml(description: TypeDescription, _lookup: TypeLookup) -> Bool {
  is_base(description, ["xml"])
}

// --- bytea ---------------------------------------------------------------------

pub fn accepts_bytea(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["bytea"])
}

pub fn encode_bytea(
  value: BitArray,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  Ok(Binary(value))
}

pub fn decode_bytea(
  value: Cell,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(BitArray, DecodeIssue) {
  binary_bytes(value)
}

// --- uuid ----------------------------------------------------------------------

pub fn accepts_uuid(description: TypeDescription, _lookup: TypeLookup) -> Bool {
  is_base(description, ["uuid"])
}

pub fn encode_uuid(
  value: Uuid,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  Ok(Binary(dream_uuid.to_bit_array(value)))
}

pub fn decode_uuid(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Uuid, DecodeIssue) {
  use bytes <- result.try(binary_bytes(value))
  dream_uuid.from_bit_array(bytes)
  |> result.replace_error(wrong_size(description, bytes))
}
