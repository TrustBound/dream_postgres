//// The shortest text of a float that reads back as the same float, in the
//// form PostgreSQL writes it: `float8` for the geometric types, and
//// `float4` for pgvector's types.
////
//// The digits are the fewest that fall between the float and its two
//// neighbours, and of those the closest to the float, as PostgreSQL's
//// Ryū code gives them. The search uses exact integer arithmetic, so no
//// step rounds.

import gleam/bit_array
import gleam/int
import gleam/result
import gleam/string

/// The text of a float of 8 bytes: `1.5`, `0.0001`, `1e-05`, `1e+15`.
pub fn float8_text(value: Float) -> String {
  float_text(
    float_parts(<<value:float-size(64)>>, fraction_bits: 52, bias: 1023),
    largest_fixed_exponent: 14,
  )
}

/// The text of a float of 4 bytes, such as an element of a `vector`:
/// `0.1`, `123456`, `1e+06`. `value` must be a float of 4 bytes, as the
/// floats of a vector are.
pub fn float4_text(value: Float) -> String {
  float_text(
    float_parts(<<value:float-size(32)>>, fraction_bits: 23, bias: 127),
    largest_fixed_exponent: 5,
  )
}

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

// The sign, the exponent and the fraction of the bits of a float. The bits
// are read as one unsigned integer through their hex text, which every
// bit array has, and then split.
fn float_parts(
  bits: BitArray,
  fraction_bits fraction_bits: Int,
  bias bias: Int,
) -> FloatParts {
  let whole =
    int.base_parse(bit_array.base16_encode(bits), 16)
    |> result.unwrap(0)
  let size = 8 * bit_array.byte_size(bits)
  let fraction_size = power_of(2, fraction_bits)
  FloatParts(
    sign: whole / power_of(2, size - 1),
    exponent: whole / fraction_size % power_of(2, size - 1 - fraction_bits),
    fraction: whole % fraction_size,
    fraction_bits:,
    bias:,
  )
}

fn float_text(
  parts: FloatParts,
  largest_fixed_exponent largest_fixed_exponent: Int,
) -> String {
  let sign = case parts.sign {
    1 -> "-"
    _ -> ""
  }
  case parts.exponent, parts.fraction {
    0, 0 -> sign <> "0"
    _, _ -> {
      let #(digits, exponent) = shortest_digits(neighbourhood(parts))
      sign <> placed_digits(digits, exponent, largest_fixed_exponent)
    }
  }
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
      fraction + power_of(2, fraction_bits),
      exponent - bias - fraction_bits,
    )
  }
  let lower_gap = case fraction == 0 && exponent > 1 {
    True -> 1
    False -> 2
  }
  let scaled_power = power - 2
  let #(multiplier, denominator) = case scaled_power >= 0 {
    True -> #(power_of(2, scaled_power), 1)
    False -> #(1, power_of(2, 0 - scaled_power))
  }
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
fn shortest_digits(around: Neighbourhood) -> #(String, Int) {
  digits_of_length(around, decimal_exponent(around), 1)
}

fn digits_of_length(
  around: Neighbourhood,
  exponent: Int,
  length: Int,
) -> #(String, Int) {
  let unit = exponent - length + 1
  let lowest = scaled(around.lowest, around.denominator, unit)
  let highest = scaled(around.highest, around.denominator, unit)
  let first = case around.ends_included {
    True -> smallest_whole_from(lowest)
    False -> smallest_whole_above(lowest)
  }
  let last = case around.ends_included {
    True -> largest_whole_to(highest)
    False -> largest_whole_below(highest)
  }
  case first <= last {
    True -> {
      let digits =
        nearest_half_to_even(scaled(around.value, around.denominator, unit))
        |> int.clamp(min: first, max: last)
      digits_and_exponent(digits, exponent, length)
    }
    False -> digits_of_length(around, exponent, length + 1)
  }
}

// The digits without the zeros at the end. A rounding up to the next power
// of ten moves the exponent up one.
fn digits_and_exponent(
  digits: Int,
  exponent: Int,
  length: Int,
) -> #(String, Int) {
  let text = without_trailing_zeros(int.to_string(digits))
  case digits == power_of(10, length) {
    True -> #(text, exponent + 1)
    False -> #(text, exponent)
  }
}

fn without_trailing_zeros(digits: String) -> String {
  case string.ends_with(digits, "0") {
    True -> without_trailing_zeros(string.drop_end(digits, 1))
    False -> digits
  }
}

// The power of ten of the float's first digit: the largest `k` with
// `10^k <= value`. A value of `n` digits over a denominator of `d` digits
// is from `10^(n-d-1)` up to `10^(n-d+1)`, so `k` is `n-d` or one less.
fn decimal_exponent(around: Neighbourhood) -> Int {
  let estimate =
    string.length(int.to_string(around.value))
    - string.length(int.to_string(around.denominator))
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
    True -> #(numerator, denominator * power_of(10, unit))
    False -> #(numerator * power_of(10, 0 - unit), denominator)
  }
}

// The whole numbers next to a positive fraction `numerator / denominator`.
fn smallest_whole_from(fraction: #(Int, Int)) -> Int {
  { fraction.0 + fraction.1 - 1 } / fraction.1
}

fn smallest_whole_above(fraction: #(Int, Int)) -> Int {
  fraction.0 / fraction.1 + 1
}

fn largest_whole_to(fraction: #(Int, Int)) -> Int {
  fraction.0 / fraction.1
}

fn largest_whole_below(fraction: #(Int, Int)) -> Int {
  { fraction.0 - 1 } / fraction.1
}

fn nearest_half_to_even(fraction: #(Int, Int)) -> Int {
  let #(numerator, denominator) = fraction
  let whole = numerator / denominator
  let twice_rest = 2 * { numerator % denominator }
  case twice_rest > denominator, twice_rest == denominator {
    True, _ -> whole + 1
    False, True -> whole + whole % 2
    False, False -> whole
  }
}

fn power_of(base: Int, exponent: Int) -> Int {
  case exponent {
    0 -> 1
    _ -> base * power_of(base, exponent - 1)
  }
}

// The digits with the decimal point where PostgreSQL puts it: in the
// digits for a first digit from `10^-4` to `10^largest_fixed_exponent`,
// and after the first digit with an exponent otherwise.
fn placed_digits(
  digits: String,
  exponent: Int,
  largest_fixed_exponent: Int,
) -> String {
  case exponent < -4 || exponent > largest_fixed_exponent {
    True -> scientific_text(digits, exponent)
    False -> fixed_text(digits, exponent)
  }
}

fn scientific_text(digits: String, exponent: Int) -> String {
  let mantissa = case string.drop_start(digits, 1) {
    "" -> digits
    rest -> string.slice(digits, 0, 1) <> "." <> rest
  }
  let exponent_sign = case exponent < 0 {
    True -> "-"
    False -> "+"
  }
  mantissa
  <> "e"
  <> exponent_sign
  <> string.pad_start(
    int.to_string(int.absolute_value(exponent)),
    to: 2,
    with: "0",
  )
}

fn fixed_text(digits: String, exponent: Int) -> String {
  let length = string.length(digits)
  case exponent < 0, exponent + 1 >= length {
    True, _ -> "0." <> string.repeat("0", -1 - exponent) <> digits
    False, True -> digits <> string.repeat("0", exponent + 1 - length)
    False, False ->
      string.slice(digits, 0, exponent + 1)
      <> "."
      <> string.drop_start(digits, exponent + 1)
  }
}
