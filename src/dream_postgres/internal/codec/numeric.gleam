//// The `numeric` codec, in PostgreSQL's binary format. The Gleam value is
//// the exact text of the number, so no digit is lost and no float rounding
//// happens.
////
//// The binary format is four 16-bit fields, then the digits:
////
//// - the number of digits;
//// - the weight, signed: the power of 10000 of the first digit;
//// - the sign: 0x0000 positive, 0x4000 negative, 0xC000 NaN, 0xD000
////   Infinity, 0xF000 -Infinity;
//// - the display scale: the number of decimal digits after the point;
//// - the digits, each from 0 to 9999, in base 10000.
////
//// Reading gives the text that PostgreSQL's `numeric_out` gives. Writing
//// takes the texts that PostgreSQL's `numeric_in` takes, and gives the
//// bytes that its `numeric_send` gives for that value.

import dream_postgres/internal/codec/value_reading.{
  type DecodeIssue, type TypeLookup, Malformed, is_base, serialize_binary_bytes,
}
import dream_postgres/raw.{type Cell, type TypeDescription, Binary}
import gleam/bit_array.{byte_size, from_string}
import gleam/int.{base_parse, max, min, to_base16}
import gleam/list.{drop_while, fold, map, reverse}
import gleam/result.{replace_error, try}
import gleam/string.{
  concat, drop_start, inspect, pad_start, repeat, replace, slice,
}

// The largest display scale, NUMERIC_DSCALE_MAX in PostgreSQL.
const largest_display_scale = 0x3FFF

// The weight is a signed 16-bit field.
const largest_weight = 32_767

const smallest_weight = -32_768

// numeric_in refuses an exponent above PG_INT32_MAX / 2.
const largest_exponent = 1_073_741_823

const positive_code = 0x0000

const negative_code = 0x4000

const not_a_number_code = 0xC000

const positive_infinity_code = 0xD000

const negative_infinity_code = 0xF000

type Sign {
  Positive
  Negative
  NotANumber
  PositiveInfinity
  NegativeInfinity
}

// Why a text is not written.
type Refusal {
  NotNumericText
  OutsideNumericRange
}

// The decimal digits of a number, before its exponent.
type DecimalDigits {
  DecimalDigits(
    digits: BitArray,
    whole_count: Int,
    fraction_count: Int,
    has_point: Bool,
  )
}

pub fn is_numeric_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["numeric"])
}

// --- Reading --------------------------------------------------------------------

pub fn deserialize_numeric(
  value: Cell,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(String, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  case bytes {
    <<
      digit_count:16,
      weight:16-signed,
      sign_code:16,
      display_scale:16,
      digit_bytes:bytes,
    >> ->
      deserialize_parts(
        digit_count,
        weight,
        sign_code,
        display_scale,
        digit_bytes,
      )
    _ -> Error(Malformed("a numeric value is cut short"))
  }
}

// --- Writing --------------------------------------------------------------------

pub fn serialize_numeric(
  value: String,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  case parse_numeric_text(from_string(value)) {
    Ok(bytes) -> Ok(Binary(bytes))
    Error(NotNumericText) -> Error(inspect(value) <> " is not a numeric value")
    Error(OutsideNumericRange) ->
      Error(inspect(value) <> " is out of range for numeric")
  }
}

fn deserialize_parts(
  digit_count: Int,
  weight: Int,
  sign_code: Int,
  display_scale: Int,
  digit_bytes: BitArray,
) -> Result(String, DecodeIssue) {
  use sign <- try(parse_sign_code(sign_code))
  use Nil <- try(validate_display_scale(display_scale))
  use digits <- try(parse_digits(digit_bytes, digit_count, []))
  Ok(format_numeric_text(sign, weight, display_scale, digits))
}

fn parse_sign_code(sign_code: Int) -> Result(Sign, DecodeIssue) {
  case sign_code {
    0x0000 -> Ok(Positive)
    0x4000 -> Ok(Negative)
    0xC000 -> Ok(NotANumber)
    0xD000 -> Ok(PositiveInfinity)
    0xF000 -> Ok(NegativeInfinity)
    _ ->
      Error(Malformed("0x" <> to_base16(sign_code) <> " is not a numeric sign"))
  }
}

fn validate_display_scale(display_scale: Int) -> Result(Nil, DecodeIssue) {
  case display_scale > largest_display_scale {
    True ->
      Error(Malformed(
        "the display scale " <> int.to_string(display_scale) <> " is too large",
      ))
    False -> Ok(Nil)
  }
}

fn parse_digits(
  bytes: BitArray,
  remaining: Int,
  reversed_digits: List(Int),
) -> Result(List(Int), DecodeIssue) {
  case remaining, bytes {
    0, <<>> -> Ok(reverse(reversed_digits))
    0, _ -> Error(Malformed("a numeric value has bytes after its digits"))
    _, <<digit:16, rest:bytes>> if digit < 10_000 ->
      parse_digits(rest, remaining - 1, [digit, ..reversed_digits])
    _, <<digit:16, _:bytes>> ->
      Error(Malformed(
        "the numeric digit " <> int.to_string(digit) <> " is not below 10000",
      ))
    _, _ -> Error(Malformed("a numeric value is cut short"))
  }
}

fn format_numeric_text(
  sign: Sign,
  weight: Int,
  display_scale: Int,
  digits: List(Int),
) -> String {
  case sign {
    NotANumber -> "NaN"
    PositiveInfinity -> "Infinity"
    NegativeInfinity -> "-Infinity"
    Positive -> format_finite_text(False, weight, display_scale, digits)
    Negative -> format_finite_text(True, weight, display_scale, digits)
  }
}

// Writes the digits as decimal text, with exactly `display_scale` digits
// after the point. Digits past the display scale are cut off, as
// numeric_recv does.
fn format_finite_text(
  negative: Bool,
  weight: Int,
  display_scale: Int,
  digits: List(Int),
) -> String {
  let decimal =
    digits
    |> map(format_digit)
    |> concat
  let point = 4 * { weight + 1 }
  let whole_digits =
    slice(decimal, 0, max(point, 0))
    <> repeat("0", point - string.length(decimal))
  let whole = trim_leading_zeros(whole_digits)
  let fraction_digits =
    repeat("0", min(-point, display_scale))
    <> drop_start(decimal, max(point, 0))
    <> repeat("0", display_scale)
  let fraction = slice(fraction_digits, 0, display_scale)
  format_sign_text(negative && !is_zero(whole <> fraction))
  <> whole
  <> format_fraction_text(fraction)
}

fn trim_leading_zeros(digits: String) -> String {
  case digits {
    "0" <> rest -> trim_leading_zeros(rest)
    "" -> "0"
    _ -> digits
  }
}

fn is_zero(digits: String) -> Bool {
  replace(digits, "0", "") == ""
}

fn format_sign_text(negative: Bool) -> String {
  case negative {
    True -> "-"
    False -> ""
  }
}

fn format_fraction_text(fraction: String) -> String {
  case fraction {
    "" -> ""
    _ -> "." <> fraction
  }
}

// Follows numeric_in: spaces, a sign, then a number or a special value,
// then spaces.
fn parse_numeric_text(bytes: BitArray) -> Result(BitArray, Refusal) {
  let text = trim_spaces(bytes)
  let #(negative, unsigned) = parse_sign(text)
  parse_unsigned_number(unsigned, negative, text)
}

// The C isspace characters: space, tab, line feed, vertical tab, form feed
// and carriage return.
fn trim_spaces(bytes: BitArray) -> BitArray {
  case bytes {
    <<character, rest:bytes>> if character == 32 -> trim_spaces(rest)
    <<character, rest:bytes>> if character >= 9 && character <= 13 ->
      trim_spaces(rest)
    _ -> bytes
  }
}

fn parse_sign(bytes: BitArray) -> #(Bool, BitArray) {
  case bytes {
    <<"+":utf8, rest:bytes>> -> #(False, rest)
    <<"-":utf8, rest:bytes>> -> #(True, rest)
    _ -> #(False, bytes)
  }
}

fn validate_spaces(bytes: BitArray) -> Result(Nil, Refusal) {
  case trim_spaces(bytes) {
    <<>> -> Ok(Nil)
    _ -> Error(NotNumericText)
  }
}

fn require_digit(bytes: BitArray) -> Result(Nil, Refusal) {
  case bytes {
    <<character, _:bytes>> if character >= 48 && character <= 57 -> Ok(Nil)
    _ -> Error(NotNumericText)
  }
}

// NaN takes no sign. The infinities take one.
fn parse_special(
  text: BitArray,
  negative: Bool,
  unsigned: BitArray,
) -> Result(BitArray, Refusal) {
  use #(sign_code, rest) <- try(get_special_value(text, negative, unsigned))
  use Nil <- try(validate_spaces(rest))
  Ok(<<0:16, 0:16, sign_code:16, 0:16>>)
}

fn get_special_value(
  text: BitArray,
  negative: Bool,
  unsigned: BitArray,
) -> Result(#(Int, BitArray), Refusal) {
  let infinity_code = case negative {
    True -> negative_infinity_code
    False -> positive_infinity_code
  }
  parse_special_value(text, unsigned, infinity_code)
}

// Removes a lowercase ASCII word from the front of the bytes, in any case.
fn trim_word(bytes: BitArray, word: BitArray) -> Result(BitArray, Nil) {
  case word, bytes {
    <<>>, _ -> Ok(bytes)
    <<expected, word_rest:bytes>>, <<actual, rest:bytes>>
      if expected == actual || expected == actual + 32
    -> trim_word(rest, word_rest)
    _, _ -> Error(Nil)
  }
}

fn parse_number(
  negative: Bool,
  unsigned: BitArray,
) -> Result(BitArray, Refusal) {
  case unsigned {
    <<"0x":utf8, rest:bytes>> | <<"0X":utf8, rest:bytes>> ->
      parse_integer(negative, rest, 16)
    <<"0o":utf8, rest:bytes>> | <<"0O":utf8, rest:bytes>> ->
      parse_integer(negative, rest, 8)
    <<"0b":utf8, rest:bytes>> | <<"0B":utf8, rest:bytes>> ->
      parse_integer(negative, rest, 2)
    _ -> parse_decimal(negative, unsigned)
  }
}

// --- Hexadecimal, octal and binary integers -----------------------------------

fn parse_integer(
  negative: Bool,
  bytes: BitArray,
  base: Int,
) -> Result(BitArray, Refusal) {
  use #(digits, rest) <- try(parse_based_digits(bytes, base, <<>>))
  use digit_text <- try(
    bit_array.to_string(digits) |> replace_error(NotNumericText),
  )
  use value <- try(
    base_parse(digit_text, base) |> replace_error(NotNumericText),
  )
  let decimal = int.to_string(value)
  use number <- try(serialize_finite_bytes(
    negative,
    from_string(decimal),
    string.length(decimal) - 1,
    0,
  ))
  use Nil <- try(validate_spaces(rest))
  Ok(number)
}

// An underscore may come before any digit, the first one too.
fn parse_based_digits(
  bytes: BitArray,
  base: Int,
  digits: BitArray,
) -> Result(#(BitArray, BitArray), Refusal) {
  case bytes, parse_based_digit(bytes, base) {
    <<character, rest:bytes>>, True ->
      parse_based_digits(rest, base, <<digits:bits, character>>)
    <<"_":utf8, rest:bytes>>, _ -> require_based_digit(rest, base, digits)
    _, _ -> Ok(#(digits, bytes))
  }
}

fn require_based_digit(
  bytes: BitArray,
  base: Int,
  digits: BitArray,
) -> Result(#(BitArray, BitArray), Refusal) {
  case parse_based_digit(bytes, base) {
    True -> parse_based_digits(bytes, base, digits)
    False -> Error(NotNumericText)
  }
}

fn parse_based_digit(bytes: BitArray, base: Int) -> Bool {
  case bytes {
    <<character, _:bytes>> -> get_digit_value(character) < base
    _ -> False
  }
}

fn get_digit_value(character: Int) -> Int {
  case character {
    _ if character >= 48 && character <= 57 -> character - 48
    _ if character >= 97 && character <= 102 -> character - 87
    _ if character >= 65 && character <= 70 -> character - 55
    _ -> 16
  }
}

// --- Decimal numbers ------------------------------------------------------------

fn parse_decimal(negative: Bool, bytes: BitArray) -> Result(BitArray, Refusal) {
  let #(start, after_point) = case bytes {
    <<".":utf8, rest:bytes>> -> #(DecimalDigits(<<>>, 0, 0, True), rest)
    _ -> #(DecimalDigits(<<>>, 0, 0, False), bytes)
  }
  use Nil <- try(require_digit(after_point))
  use #(mantissa, rest) <- try(parse_decimal_digits(after_point, start))
  use #(exponent, rest) <- try(parse_exponent(rest))
  use Nil <- try(validate_spaces(rest))
  serialize_finite_bytes(
    negative,
    mantissa.digits,
    mantissa.whole_count - 1 + exponent,
    max(mantissa.fraction_count - exponent, 0),
  )
}

// A point may not be followed by an underscore, and an underscore must be
// followed by a digit.
fn parse_decimal_digits(
  bytes: BitArray,
  state: DecimalDigits,
) -> Result(#(DecimalDigits, BitArray), Refusal) {
  case bytes {
    <<character, rest:bytes>> if character >= 48 && character <= 57 ->
      parse_decimal_digits(rest, add_digit(state, character))
    <<".":utf8, _:bytes>> if state.has_point -> Error(NotNumericText)
    <<".":utf8, "_":utf8, _:bytes>> -> Error(NotNumericText)
    <<".":utf8, rest:bytes>> ->
      parse_decimal_digits(rest, DecimalDigits(..state, has_point: True))
    <<"_":utf8, rest:bytes>> -> parse_decimal_separator(rest, state)
    _ -> Ok(#(state, bytes))
  }
}

fn add_digit(state: DecimalDigits, character: Int) -> DecimalDigits {
  let digits = <<state.digits:bits, character>>
  case state.has_point {
    True ->
      DecimalDigits(..state, digits:, fraction_count: state.fraction_count + 1)
    False -> DecimalDigits(..state, digits:, whole_count: state.whole_count + 1)
  }
}

fn parse_exponent(bytes: BitArray) -> Result(#(Int, BitArray), Refusal) {
  case bytes {
    <<"e":utf8, rest:bytes>> | <<"E":utf8, rest:bytes>> ->
      parse_signed_exponent(rest)
    _ -> Ok(#(0, bytes))
  }
}

fn parse_signed_exponent(bytes: BitArray) -> Result(#(Int, BitArray), Refusal) {
  let #(negative, unsigned) = parse_sign(bytes)
  use Nil <- try(require_digit(unsigned))
  use #(size, rest) <- try(parse_exponent_digits(unsigned, 0))
  case negative {
    True -> Ok(#(-size, rest))
    False -> Ok(#(size, rest))
  }
}

fn parse_exponent_digits(
  bytes: BitArray,
  size: Int,
) -> Result(#(Int, BitArray), Refusal) {
  case bytes {
    <<character, rest:bytes>> if character >= 48 && character <= 57 ->
      validate_exponent(size * 10 + character - 48, rest)
    <<"_":utf8, rest:bytes>> -> parse_exponent_separator(rest, size)
    _ -> Ok(#(size, bytes))
  }
}

fn validate_exponent(
  size: Int,
  rest: BitArray,
) -> Result(#(Int, BitArray), Refusal) {
  case size > largest_exponent {
    True -> Error(OutsideNumericRange)
    False -> parse_exponent_digits(rest, size)
  }
}

// --- The binary value -----------------------------------------------------------

// Groups the decimal digits in base 10000, as set_var_from_str does, and
// strips the zero digits at both ends. `decimal_weight` is the power of 10
// of the first decimal digit.
fn serialize_finite_bytes(
  negative: Bool,
  decimal_digits: BitArray,
  decimal_weight: Int,
  display_scale: Int,
) -> Result(BitArray, Refusal) {
  let first_weight = case decimal_weight >= 0 {
    True -> decimal_weight / 4
    False -> 0 - { { -decimal_weight - 1 } / 4 + 1 }
  }
  let offset = { first_weight + 1 } * 4 - { decimal_weight + 1 }
  let padding = { 4 - { offset + byte_size(decimal_digits) } % 4 } % 4
  let padded = <<
    zeros(offset):bits,
    decimal_digits:bits,
    zeros(padding):bits,
  >>
  let #(leading_stripped, weight) =
    trim_leading_zero_digits(split_digit_groups(padded, []), first_weight)
  let digits =
    leading_stripped
    |> reverse
    |> drop_while(is_zero_digit)
    |> reverse
  serialize_numeric_bytes(negative, digits, weight, display_scale)
}

fn zeros(count: Int) -> BitArray {
  from_string(repeat("0", count))
}

fn split_digit_groups(
  bytes: BitArray,
  reversed_digits: List(Int),
) -> List(Int) {
  case bytes {
    <<first, second, third, fourth, rest:bytes>> -> {
      let digit =
        { first - 48 }
        * 1000
        + { second - 48 }
        * 100
        + { third - 48 }
        * 10
        + { fourth - 48 }
      split_digit_groups(rest, [digit, ..reversed_digits])
    }
    _ -> reverse(reversed_digits)
  }
}

fn trim_leading_zero_digits(
  digits: List(Int),
  weight: Int,
) -> #(List(Int), Int) {
  case digits {
    [0, ..rest] -> trim_leading_zero_digits(rest, weight - 1)
    _ -> #(digits, weight)
  }
}

// A zero is positive, with weight 0. numeric_in refuses a weight or a
// display scale that its stored format cannot hold.
fn serialize_numeric_bytes(
  negative: Bool,
  digits: List(Int),
  weight: Int,
  display_scale: Int,
) -> Result(BitArray, Refusal) {
  let #(sign_code, weight) = get_sign_and_weight(digits, negative, weight)
  let fits = is_valid_header(weight, display_scale)
  serialize_numeric_digits(fits, digits, weight, sign_code, display_scale)
}

fn format_digit(digit) {
  pad_start(int.to_string(digit), 4, "0")
}

fn is_zero_digit(digit) -> Bool {
  digit == 0
}

fn append_digit(bytes, digit) {
  <<bytes:bits, digit:16>>
}

fn parse_unsigned_number(unsigned: BitArray, negative: Bool, text: BitArray) {
  case unsigned {
    <<character, _:bytes>> if character >= 48 && character <= 57 ->
      parse_number(negative, unsigned)
    <<".":utf8, _:bytes>> -> parse_number(negative, unsigned)
    _ -> parse_special(text, negative, unsigned)
  }
}

fn parse_special_value(text: BitArray, unsigned: BitArray, infinity_code: Int) {
  case
    trim_word(text, <<"nan":utf8>>),
    trim_word(unsigned, <<"infinity":utf8>>),
    trim_word(unsigned, <<"inf":utf8>>)
  {
    Ok(rest), _, _ -> Ok(#(not_a_number_code, rest))
    _, Ok(rest), _ -> Ok(#(infinity_code, rest))
    _, _, Ok(rest) -> Ok(#(infinity_code, rest))
    _, _, _ -> Error(NotNumericText)
  }
}

fn parse_decimal_separator(rest: BitArray, state: DecimalDigits) {
  use Nil <- try(require_digit(rest))
  parse_decimal_digits(rest, state)
}

fn parse_exponent_separator(rest: BitArray, size: Int) {
  use Nil <- try(require_digit(rest))
  parse_exponent_digits(rest, size)
}

fn get_sign_and_weight(digits: List(Int), negative: Bool, weight: Int) {
  case digits, negative {
    [], _ -> #(positive_code, 0)
    _, True -> #(negative_code, weight)
    _, False -> #(positive_code, weight)
  }
}

fn is_valid_weight(weight: Int) -> Bool {
  weight <= largest_weight && weight >= smallest_weight
}

fn is_valid_header(weight: Int, display_scale: Int) -> Bool {
  is_valid_weight(weight) && display_scale <= largest_display_scale
}

fn serialize_numeric_digits(
  fits: Bool,
  digits: List(Int),
  weight: Int,
  sign_code: Int,
  display_scale: Int,
) {
  case fits {
    True ->
      Ok(fold(
        digits,
        <<
          list.length(digits):16,
          weight:16,
          sign_code:16,
          display_scale:16,
        >>,
        append_digit,
      ))
    False -> Error(OutsideNumericRange)
  }
}
