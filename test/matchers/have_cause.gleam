//// A matcher that gives the cause of a Dream error.

import dream_errors.{type Error, get_cause}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}

/// Give the cause of the error, the package's own error.
///
/// ## Example
///
/// ```gleam
/// runner.one(query, row, executor, [])
/// |> should
/// |> be_error()
/// |> have_cause()
/// |> have_reason()
/// |> be_equal(TooManyRows)
/// |> or_fail_with("Expected TooManyRows")
/// ```
pub fn have_cause(result: MatchResult(Error(cause))) -> MatchResult(cause) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(error) -> MatchOk(get_cause(error))
  }
}
