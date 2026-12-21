//// The parts that every codec uses to read a value and to check a type:
//// the type lookup, the reasons a value cannot be read, and the helpers
//// that read bytes. The codec type itself is in `codec_type`.
////
//// This module is internal to Dream Postgres.

import dream_postgres/raw.{
  type Cell, type TypeDescription, Array, Base, Binary, Composite, Domain, Enum,
  Multirange, Null, Pseudo, Range, Text,
}
import gleam/bit_array.{byte_size}
import gleam/int
import gleam/list.{contains}
import gleam/result.{replace_error, try}

/// Finds what a type OID is. Dream Postgres gives each codec a lookup on
/// the type catalog of the connection, so a codec of an array, a range or a
/// composite can find the types of its parts.
pub type TypeLookup =
  fn(Int) -> Result(TypeDescription, Nil)

/// Why a codec could not read a value.
pub type DecodeIssue {
  /// The value is NULL, and the codec does not take NULL.
  NullValue
  /// The value is valid, and the codec's Gleam type cannot hold it, for
  /// example `infinity` for a finite timestamp, or `NaN` for a `Float`.
  OutOfRange(value: String)
  /// The bytes are not a valid value of the type.
  Malformed(reason: String)
}

pub fn is_base(description: TypeDescription, names: List(String)) -> Bool {
  case description.kind {
    Base -> contains(names, description.name)
    Enum(..)
    | Composite(..)
    | Domain(..)
    | Range(..)
    | Multirange(..)
    | Array(..)
    | Pseudo -> False
  }
}

pub fn serialize_binary_bytes(value: Cell) -> Result(BitArray, DecodeIssue) {
  case value {
    Binary(bytes:) | Text(bytes:) -> Ok(bytes)
    Null -> Error(NullValue)
  }
}

pub fn parse_utf8_text(value: Cell) -> Result(String, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  serialize_utf8_text(bytes)
}

pub fn serialize_utf8_text(bytes: BitArray) -> Result(String, DecodeIssue) {
  bit_array.to_string(bytes)
  |> replace_error(Malformed("the text is not UTF-8"))
}

pub fn create_size_error(
  description: TypeDescription,
  bytes: BitArray,
) -> DecodeIssue {
  Malformed(
    int.to_string(byte_size(bytes))
    <> " bytes are not a "
    <> description.name
    <> " value",
  )
}

/// Reads one float8 from the front of the bytes. `NaN` and the infinities,
/// which a `Float` cannot hold, give `OutOfRange`.
pub fn parse_float8(
  bytes: BitArray,
) -> Result(#(Float, BitArray), DecodeIssue) {
  case bytes {
    <<number:float-size(64), rest:bits>> -> Ok(#(number, rest))
    <<sign:size(1), 2047:size(11), fraction:size(52), _:bits>> ->
      Error(OutOfRange(parse_special_float(sign, fraction)))
    _ -> Error(Malformed("a float8 is cut short"))
  }
}

/// The name of a float with an exponent of all ones: an infinity (no
/// fraction) or NaN.
pub fn parse_special_float(sign: Int, fraction: Int) -> String {
  case fraction, sign {
    0, 0 -> "Infinity"
    0, _ -> "-Infinity"
    _, _ -> "NaN"
  }
}
