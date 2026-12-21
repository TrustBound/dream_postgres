//// A matcher that gives the client reason of a state question that the connection process did not answer.

import dream_postgres/error.{type Reason}
import dream_postgres/internal/driver/connection/request_failure.{
  type ConnectionStateError,
}
import dream_postgres/internal/query/driver_executor.{
  create_connection_state_error_reason,
}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}

/// Give the client reason of a state question that the connection process did not answer, as the client sees it.
///
/// ## Example
///
/// ```gleam
/// connection_request_failure.ProcessGone
/// |> should
/// |> map_connection_state_error()
/// |> be_equal(error.ConnectionProcessDown)
/// |> or_fail_with("Expected ConnectionProcessDown")
/// ```
pub fn map_connection_state_error(
  result: MatchResult(ConnectionStateError),
) -> MatchResult(Reason) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(state_error) ->
      MatchOk(create_connection_state_error_reason(state_error))
  }
}
