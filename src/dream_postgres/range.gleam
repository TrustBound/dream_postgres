//// The Gleam value of PostgreSQL's range and multirange types, for any
//// element type: `int4range`, `daterange`, `tstzrange` and a range type
//// that an app makes.

import gleam/list.{any, contains}
import gleam/string.{replace, to_utf_codepoints, utf_codepoint_to_int}

/// One end of a range.
pub type Bound(a) {
  /// No limit on this side.
  Unbounded
  /// The range holds this value.
  Inclusive(a)
  /// The range stops just before this value.
  Exclusive(a)
}

/// A range: empty, or the values between two bounds.
pub type Range(a) {
  EmptyRange
  Range(lower: Bound(a), upper: Bound(a))
}

/// The text of a range, as PostgreSQL writes it: `[1,10)`, `(,5)` or
/// `empty`. `element_to_string` gives the text of each bound. A bound is
/// quoted when it is empty or holds a space, a comma, a quote, a
/// backslash or a bracket, with each quote and backslash doubled.
///
/// PostgreSQL keeps a range of integers or dates in one form: `[1,11)`
/// for `[1,10]`. The text is that of the range as given, so a range read
/// from PostgreSQL has the server's text.
pub fn range_to_string(
  range: Range(a),
  element_to_string: fn(a) -> String,
) -> String {
  case range {
    EmptyRange -> "empty"
    Range(lower:, upper:) ->
      format_lower_bound_text(lower, element_to_string)
      <> ","
      <> format_upper_bound_text(upper, element_to_string)
  }
}

fn format_lower_bound_text(
  bound: Bound(a),
  element_to_string: fn(a) -> String,
) -> String {
  case bound {
    Unbounded -> "("
    Inclusive(value) -> "[" <> format_bound_value_text(element_to_string(value))
    Exclusive(value) -> "(" <> format_bound_value_text(element_to_string(value))
  }
}

fn format_upper_bound_text(
  bound: Bound(a),
  element_to_string: fn(a) -> String,
) -> String {
  case bound {
    Unbounded -> ")"
    Inclusive(value) -> format_bound_value_text(element_to_string(value)) <> "]"
    Exclusive(value) -> format_bound_value_text(element_to_string(value)) <> ")"
  }
}

fn format_bound_value_text(text: String) -> String {
  case is_quoted_bound(text) {
    True -> "\"" <> serialize_quoted_text(text) <> "\""
    False -> text
  }
}

fn serialize_quoted_text(text: String) -> String {
  text
  |> replace("\\", "\\\\")
  |> replace("\"", "\"\"")
}

// The characters that make PostgreSQL quote a bound: the quote, the
// backslash, the brackets, the comma and white space.
fn has_special_characters(character: UtfCodepoint) -> Bool {
  contains(
    [34, 92, 40, 41, 91, 93, 44, 32, 9, 10, 11, 12, 13],
    utf_codepoint_to_int(character),
  )
}

fn is_quoted_bound(text: String) -> Bool {
  text == "" || any(to_utf_codepoints(text), has_special_characters)
}
