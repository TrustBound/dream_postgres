//// A matcher that gives the client reason of a request that failed on its connection.

import dream_postgres/error.{type Reason}
import dream_postgres/internal/driver/connection/request_failure.{
  type RequestFailure,
}
import dream_postgres/internal/query/driver_executor.{
  create_request_failure_reason,
}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}
import gleam/function.{identity}

/// Give the client reason of a request that failed on its connection, as the client sees it.
///
/// ## Example
///
/// ```gleam
/// connection_request_failure.ConnectionProcessDown
/// |> should
/// |> map_request_failure()
/// |> be_equal(error.ConnectionProcessDown)
/// |> or_fail_with("Expected ConnectionProcessDown")
/// ```
pub fn map_request_failure(
  result: MatchResult(RequestFailure(String)),
) -> MatchResult(Reason) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(request_failure) ->
      MatchOk(create_request_failure_reason(request_failure, identity))
  }
}
