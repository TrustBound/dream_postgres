//// A matcher that gives the client reason of a failed prepare.

import dream_postgres/error.{type Reason}
import dream_postgres/internal/driver/connection/request_failure.{
  type PrepareError,
}
import dream_postgres/internal/query/driver_executor.{
  create_prepare_error_reason,
}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}
import fixtures/endpoints.{example_endpoint}
import gleam/function.{identity}

/// Give the client reason of a failed prepare, as the client sees it.
///
/// ## Example
///
/// ```gleam
/// connection_request_failure.PrepareFailed(connection_request_failure.ConnectionProcessDown)
/// |> should
/// |> map_prepare_error()
/// |> be_equal(error.ConnectionProcessDown)
/// |> or_fail_with("Expected ConnectionProcessDown")
/// ```
pub fn map_prepare_error(
  result: MatchResult(PrepareError(String)),
) -> MatchResult(Reason) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(prepare_error) ->
      MatchOk(create_prepare_error_reason(
        prepare_error,
        example_endpoint(),
        identity,
      ))
  }
}
