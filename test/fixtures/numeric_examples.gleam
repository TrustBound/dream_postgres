//// Numeric values in PostgreSQL's binary format.

import gleam/list.{fold, length}

/// The sign code of a positive numeric value.
pub const positive_sign = 0x0000

/// The sign code of a negative numeric value.
pub const negative_sign = 0x4000

/// The binary numeric value: digit count, weight, sign code, display scale,
/// and the base-10000 digits.
///
/// ## Example
///
/// ```gleam
/// numeric_examples.numeric_value(0, positive_sign, 4, [1234, 5600])
/// // -> the bytes of 1234.5600
/// ```
pub fn numeric_value(
  weight: Int,
  sign_code: Int,
  display_scale: Int,
  digits: List(Int),
) -> BitArray {
  fold(
    digits,
    <<length(digits):16, weight:16, sign_code:16, display_scale:16>>,
    fn(bytes, digit) { <<bytes:bits, digit:16>> },
  )
}
