//// Checks that a text is a prefix, then one character repeated, then a
//// suffix.

import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import gleam/option.{Some}
import gleam/string

/// Gives the text when it starts with the prefix, then holds the character
/// the given number of times, then ends with the suffix. It checks the
/// parts, so a text of many thousand characters needs no written-out
/// expected value. A failure shows the length of the text.
///
/// ```gleam
/// "1000"
/// |> should
/// |> be_repeated_text(prefix: "1", character: "0", count: 3, suffix: "")
/// |> or_fail_with("Expected a one and three zeros")
/// ```
pub fn be_repeated_text(
  result: MatchResult(String),
  prefix prefix: String,
  character character: String,
  count count: Int,
  suffix suffix: String,
) -> MatchResult(String) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(text) -> check_text(text, prefix, character, count, suffix)
  }
}

fn check_text(
  text: String,
  prefix: String,
  character: String,
  count: Int,
  suffix: String,
) -> MatchResult(String) {
  let middle =
    text
    |> string.drop_start(string.length(prefix))
    |> string.drop_end(string.length(suffix))
  let has_edges =
    string.starts_with(text, prefix) && string.ends_with(text, suffix)
  let is_repeated =
    string.length(middle) == count
    && string.replace(middle, character, "") == ""
  case has_edges && is_repeated {
    True -> MatchOk(text)
    False -> repeated_text_failure(text)
  }
}

fn repeated_text_failure(text: String) -> MatchResult(String) {
  MatchFailed(AssertionFailure(
    operator: "be_repeated_text",
    message: "",
    payload: Some(CustomMatcherFailure(
      actual: "a text of "
        <> string.inspect(string.length(text))
        <> " characters",
      description: "Expected the prefix, the repeated character and the suffix",
    )),
  ))
}
