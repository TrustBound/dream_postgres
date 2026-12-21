//// A matcher that reads the bytes of the chain as UTF-8 text, with
//// U+FFFD in place of each part that is not UTF-8.

import dream_postgres/internal/driver/replacement_text.{
  get_text_with_replacements,
}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}

/// Give the text of the bytes, as the driver reads the text of an error or
/// a notice. The chain goes on with the text.
///
/// ## Example
///
/// ```gleam
/// <<"a":utf8, 0xE6, 0x9C>>
/// |> should
/// |> read_with_replacements()
/// |> be_equal("a\u{FFFD}")
/// |> or_fail_with("Expected one replacement for the cut character")
/// ```
pub fn read_with_replacements(
  result: MatchResult(BitArray),
) -> MatchResult(String) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(bytes) -> MatchOk(get_text_with_replacements(bytes))
  }
}
