//// Extracts the SQLSTATE code of a fixed statement that the server
//// refused.

import dream_postgres/internal/driver/connection/request_failure.{
  type FixedStatementError, FixedStatementRefused,
}
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import gleam/option.{Some}
import gleam/string.{inspect}

/// Gives the SQLSTATE code of a `FixedStatementRefused`. Fails for other
/// errors.
///
/// ```gleam
/// check_connection_works(connection, 5000)
/// |> should
/// |> be_error
/// |> extract_fixed_statement_refusal_code
/// |> be_equal("25P02")
/// |> or_fail_with("Expected 25P02")
/// ```
pub fn extract_fixed_statement_refusal_code(
  result: MatchResult(FixedStatementError(String)),
) -> MatchResult(String) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(error) -> code_of(error)
  }
}

fn code_of(error: FixedStatementError(String)) -> MatchResult(String) {
  case error {
    FixedStatementRefused(report, _status) -> MatchOk(report.code)
    _other ->
      MatchFailed(AssertionFailure(
        operator: "extract_fixed_statement_refusal_code",
        message: "",
        payload: Some(CustomMatcherFailure(
          actual: inspect(error),
          description: "Expected FixedStatementRefused",
        )),
      ))
  }
}
