//// Reads bytes as UTF-8 text, with U+FFFD in place of each part that is
//// not UTF-8, as the Unicode Standard recommends (section 3.9, "U+FFFD
//// Substitution of Maximal Subparts") and Python's `errors="replace"`
//// does.
////
//// PostgreSQL can send such bytes in a notice on a UTF-8 session: its
//// pretty node dump cuts lines at 78 bytes, inside a character of more
//// than one byte.
////
//// This module is internal to Dream Postgres.

import gleam/bit_array.{to_string}
import gleam/string.{from_utf_codepoints}

/// The text of the bytes. Each maximal subpart of an ill-formed sequence
/// becomes one U+FFFD: a lead byte with the continuation bytes that could
/// still have made a character, or one byte that no character starts
/// with. `<<"caf":utf8, 0xC3>>` is `"caf\u{FFFD}"`.
pub fn get_text_with_replacements(bytes: BitArray) -> String {
  case to_string(bytes) {
    Ok(text) -> text
    Error(Nil) -> replaced(bytes, "")
  }
}

fn replaced(bytes: BitArray, text: String) -> String {
  case bytes {
    <<character:utf8_codepoint, rest:bytes>> ->
      replaced(rest, text <> from_utf_codepoints([character]))
    <<lead, rest:bytes>> ->
      replaced(
        get_after_subpart(rest, get_continuation_ranges(lead)),
        text <> "\u{FFFD}",
      )
    _ -> text
  }
}

// The bytes after the continuation bytes of a maximal subpart: those that
// fall in the ranges that a well-formed sequence of the lead byte allows,
// in order, up to the first that does not.
fn get_after_subpart(bytes: BitArray, ranges: List(#(Int, Int))) -> BitArray {
  case ranges, bytes {
    [#(lowest, highest), ..more], <<byte, rest:bytes>>
      if byte >= lowest && byte <= highest
    -> get_after_subpart(rest, more)
    _, _ -> bytes
  }
}

const any_continuation = #(0x80, 0xBF)

// The ranges of the continuation bytes after a lead byte, from table 3-7
// of the Unicode Standard. A byte that starts no character has none.
fn get_continuation_ranges(lead: Int) -> List(#(Int, Int)) {
  case lead {
    0xE0 -> [#(0xA0, 0xBF), any_continuation]
    0xED -> [#(0x80, 0x9F), any_continuation]
    0xF0 -> [#(0x90, 0xBF), any_continuation, any_continuation]
    0xF4 -> [#(0x80, 0x8F), any_continuation, any_continuation]
    _ if lead >= 0xC2 && lead <= 0xDF -> [any_continuation]
    _ if lead >= 0xE1 && lead <= 0xEF -> [any_continuation, any_continuation]
    _ if lead >= 0xF1 && lead <= 0xF3 -> [
      any_continuation,
      any_continuation,
      any_continuation,
    ]
    _ -> []
  }
}
