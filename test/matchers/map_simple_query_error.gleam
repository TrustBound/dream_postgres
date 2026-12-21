//// A matcher that gives the client reason of a failed simple query.

import dream_postgres/error.{type Reason}
import dream_postgres/internal/driver/connection/request_failure.{
  type SimpleQueryError,
}
import dream_postgres/internal/query/driver_executor.{
  create_simple_query_error_reason,
}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}
import fixtures/endpoints.{example_endpoint}

/// Give the client reason of a failed simple query, as the client sees it.
///
/// ## Example
///
/// ```gleam
/// connection_request_failure.SimpleQueryCopyRefused([])
/// |> should
/// |> map_simple_query_error()
/// |> be_equal(error.CopyStatementRefused(statements_run: 0))
/// |> or_fail_with("Expected CopyStatementRefused")
/// ```
pub fn map_simple_query_error(
  result: MatchResult(SimpleQueryError(String)),
) -> MatchResult(Reason) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(simple_query_error) ->
      MatchOk(create_simple_query_error_reason(
        simple_query_error,
        example_endpoint(),
      ))
  }
}
