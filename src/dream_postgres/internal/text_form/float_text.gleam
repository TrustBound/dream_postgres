//// The shortest text of a float that reads back as the same float, in the
//// form PostgreSQL writes it: `float8` for the geometric types, and
//// `float4` for pgvector's types.
////
//// The digits are the fewest that fall between the float and its two
//// neighbours, and of those the closest to the float, as PostgreSQL's
//// Ryū code gives them. The search uses exact integer arithmetic, so no
//// step rounds.

import gleam/bit_array.{base16_encode, byte_size}
import gleam/int.{absolute_value, base_parse, clamp, to_string}
import gleam/result.{unwrap}
import gleam/string.{drop_end, drop_start, ends_with, pad_start, repeat, slice}

// The bits of an IEEE 754 float.
type FloatParts {
  FloatParts(
    sign: Int,
    exponent: Int,
    fraction: Int,
    fraction_bits: Int,
    bias: Int,
  )
}

// The float and the two ends of the values that read as it, as numerators
// over one denominator. `ends_included` says whether a value at an end
// reads as the float, which is so when the float's significand is even.
type Neighbourhood {
  Neighbourhood(
    value: Int,
    lowest: Int,
    highest: Int,
    denominator: Int,
    ends_included: Bool,
  )
}

/// The text of a float of 8 bytes: `1.5`, `0.0001`, `1e-05`, `1e+15`.
pub fn format_float8_text(value: Float) -> String {
  format_float_text(
    float_parts(<<value:float-size(64)>>, fraction_bits: 52, bias: 1023),
    largest_fixed_exponent: 14,
  )
}

/// The text of a float of 4 bytes, such as an element of a `vector`:
/// `0.1`, `123456`, `1e+06`. `value` must be a float of 4 bytes, as the
/// floats of a vector are.
pub fn format_float4_text(value: Float) -> String {
  format_float_text(
    float_parts(<<value:float-size(32)>>, fraction_bits: 23, bias: 127),
    largest_fixed_exponent: 5,
  )
}

// The sign, the exponent and the fraction of the bits of a float. The bits
// are read as one unsigned integer through their hex text, which every
// bit array has, and then split.
fn float_parts(
  bits: BitArray,
  fraction_bits fraction_bits: Int,
  bias bias: Int,
) -> FloatParts {
  let whole =
    base_parse(base16_encode(bits), 16)
    |> unwrap(0)
  let size = 8 * byte_size(bits)
  let fraction_size = serialize_power_of(2, fraction_bits)
  FloatParts(
    sign: whole / serialize_power_of(2, size - 1),
    exponent: whole
      / fraction_size
      % serialize_power_of(2, size - 1 - fraction_bits),
    fraction: whole % fraction_size,
    fraction_bits:,
    bias:,
  )
}

fn format_float_text(
  parts: FloatParts,
  largest_fixed_exponent largest_fixed_exponent: Int,
) -> String {
  let sign = case parts.sign {
    1 -> "-"
    _ -> ""
  }
  format_float_parts(parts, sign, largest_fixed_exponent)
}

// The float's significand and the power of two it is scaled by, then the
// values half way to each neighbour. Every number is times 4, so the half
// way points are whole. The neighbour below is closer when the significand
// is the smallest of its exponent.
fn neighbourhood(parts: FloatParts) -> Neighbourhood {
  let FloatParts(exponent:, fraction:, fraction_bits:, bias:, ..) = parts
  let #(significand, power) = case exponent {
    0 -> #(fraction, 1 - bias - fraction_bits)
    _ -> #(
      fraction + serialize_power_of(2, fraction_bits),
      exponent - bias - fraction_bits,
    )
  }
  let lower_gap = get_lower_margin(fraction, exponent)
  let scaled_power = power - 2
  let #(multiplier, denominator) = get_scaled_bounds(scaled_power)
  Neighbourhood(
    value: 4 * significand * multiplier,
    lowest: { 4 * significand - lower_gap } * multiplier,
    highest: { 4 * significand + 2 } * multiplier,
    denominator:,
    ends_included: significand % 2 == 0,
  )
}

// The fewest decimal digits that read as the float, and the power of ten
// of the first digit.
fn serialize_shortest_digits(around: Neighbourhood) -> #(String, Int) {
  serialize_digits_of_length(around, serialize_decimal_exponent(around), 1)
}

fn serialize_digits_of_length(
  around: Neighbourhood,
  exponent: Int,
  length: Int,
) -> #(String, Int) {
  let unit = exponent - length + 1
  let lowest = scaled(around.lowest, around.denominator, unit)
  let highest = scaled(around.highest, around.denominator, unit)
  let first = case around.ends_included {
    True -> serialize_smallest_whole_from(lowest)
    False -> serialize_smallest_whole_above(lowest)
  }
  let last = get_last_digit(around, highest)
  find_digits(first, last, around, unit, exponent, length)
}

// The digits without the zeros at the end. A rounding up to the next power
// of ten moves the exponent up one.
fn serialize_digits_and_exponent(
  digits: Int,
  exponent: Int,
  length: Int,
) -> #(String, Int) {
  let text = trim_trailing_zeros(to_string(digits))
  case digits == serialize_power_of(10, length) {
    True -> #(text, exponent + 1)
    False -> #(text, exponent)
  }
}

fn trim_trailing_zeros(digits: String) -> String {
  case ends_with(digits, "0") {
    True -> trim_trailing_zeros(drop_end(digits, 1))
    False -> digits
  }
}

// The power of ten of the float's first digit: the largest `k` with
// `10^k <= value`. A value of `n` digits over a denominator of `d` digits
// is from `10^(n-d-1)` up to `10^(n-d+1)`, so `k` is `n-d` or one less.
fn serialize_decimal_exponent(around: Neighbourhood) -> Int {
  let estimate =
    string.length(to_string(around.value))
    - string.length(to_string(around.denominator))
  let #(numerator, denominator) =
    scaled(around.value, around.denominator, estimate)
  case numerator < denominator {
    True -> estimate - 1
    False -> estimate
  }
}

// `numerator / denominator` divided by `10^unit`, as a fraction.
fn scaled(numerator: Int, denominator: Int, unit: Int) -> #(Int, Int) {
  case unit >= 0 {
    True -> #(numerator, denominator * serialize_power_of(10, unit))
    False -> #(numerator * serialize_power_of(10, 0 - unit), denominator)
  }
}

// The whole numbers next to a positive fraction `numerator / denominator`.
fn serialize_smallest_whole_from(fraction: #(Int, Int)) -> Int {
  { fraction.0 + fraction.1 - 1 } / fraction.1
}

fn serialize_smallest_whole_above(fraction: #(Int, Int)) -> Int {
  fraction.0 / fraction.1 + 1
}

fn serialize_largest_whole_to(fraction: #(Int, Int)) -> Int {
  fraction.0 / fraction.1
}

fn serialize_largest_whole_below(fraction: #(Int, Int)) -> Int {
  { fraction.0 - 1 } / fraction.1
}

fn nearest_half_to_even(fraction: #(Int, Int)) -> Int {
  let #(numerator, denominator) = fraction
  let whole = numerator / denominator
  let twice_rest = 2 * { numerator % denominator }
  get_rounded_digits(twice_rest, denominator, whole)
}

fn serialize_power_of(base: Int, exponent: Int) -> Int {
  case exponent {
    0 -> 1
    _ -> base * serialize_power_of(base, exponent - 1)
  }
}

// The digits with the decimal point where PostgreSQL puts it: in the
// digits for a first digit from `10^-4` to `10^largest_fixed_exponent`,
// and after the first digit with an exponent otherwise.
fn serialize_placed_digits(
  digits: String,
  exponent: Int,
  largest_fixed_exponent: Int,
) -> String {
  case is_scientific(exponent, largest_fixed_exponent) {
    True -> format_scientific_text(digits, exponent)
    False -> format_fixed_text(digits, exponent)
  }
}

fn format_scientific_text(digits: String, exponent: Int) -> String {
  let mantissa = case drop_start(digits, 1) {
    "" -> digits
    rest -> slice(digits, 0, 1) <> "." <> rest
  }
  let exponent_sign = get_exponent_sign(exponent)
  mantissa
  <> "e"
  <> exponent_sign
  <> pad_start(to_string(absolute_value(exponent)), to: 2, with: "0")
}

fn format_fixed_text(digits: String, exponent: Int) -> String {
  let length = string.length(digits)
  format_fixed_digits(exponent, length, digits)
}

fn format_finite_float(
  parts: FloatParts,
  sign: String,
  largest_fixed_exponent: Int,
) {
  let #(digits, exponent) = serialize_shortest_digits(neighbourhood(parts))
  sign <> serialize_placed_digits(digits, exponent, largest_fixed_exponent)
}

fn format_float_parts(
  parts: FloatParts,
  sign: String,
  largest_fixed_exponent: Int,
) {
  case parts.exponent, parts.fraction {
    0, 0 -> sign <> "0"
    _, _ -> format_finite_float(parts, sign, largest_fixed_exponent)
  }
}

fn has_shorter_lower_bound(fraction: Int, exponent: Int) -> Bool {
  fraction == 0 && exponent > 1
}

fn get_lower_margin(fraction: Int, exponent: Int) {
  case has_shorter_lower_bound(fraction, exponent) {
    True -> 1
    False -> 2
  }
}

fn get_scaled_bounds(scaled_power: Int) {
  case scaled_power >= 0 {
    True -> #(serialize_power_of(2, scaled_power), 1)
    False -> #(1, serialize_power_of(2, 0 - scaled_power))
  }
}

fn get_last_digit(around: Neighbourhood, highest: #(Int, Int)) {
  case around.ends_included {
    True -> serialize_largest_whole_to(highest)
    False -> serialize_largest_whole_below(highest)
  }
}

fn format_nearest_digits(
  around: Neighbourhood,
  unit: Int,
  first: Int,
  last: Int,
  exponent: Int,
  length: Int,
) {
  let digits =
    nearest_half_to_even(scaled(around.value, around.denominator, unit))
    |> clamp(min: first, max: last)
  serialize_digits_and_exponent(digits, exponent, length)
}

fn find_digits(
  first: Int,
  last: Int,
  around: Neighbourhood,
  unit: Int,
  exponent: Int,
  length: Int,
) {
  case first <= last {
    True -> format_nearest_digits(around, unit, first, last, exponent, length)
    False -> serialize_digits_of_length(around, exponent, length + 1)
  }
}

fn get_rounded_digits(twice_rest: Int, denominator: Int, whole: Int) {
  case twice_rest > denominator, twice_rest == denominator {
    True, _ -> whole + 1
    False, True -> whole + whole % 2
    False, False -> whole
  }
}

fn is_scientific(exponent: Int, largest_fixed_exponent: Int) -> Bool {
  exponent < -4 || exponent > largest_fixed_exponent
}

fn get_exponent_sign(exponent: Int) {
  case exponent < 0 {
    True -> "-"
    False -> "+"
  }
}

fn format_fixed_digits(exponent: Int, length: Int, digits: String) {
  case exponent < 0, exponent + 1 >= length {
    True, _ -> "0." <> repeat("0", -1 - exponent) <> digits
    False, True -> digits <> repeat("0", exponent + 1 - length)
    False, False ->
      slice(digits, 0, exponent + 1) <> "." <> drop_start(digits, exponent + 1)
  }
}
