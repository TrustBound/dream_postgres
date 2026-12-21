//// A matcher that maps a failed unsubscribe of the driver to its client reason.

import dream_postgres/error.{type Reason}
import dream_postgres/internal/driver/listener.{type UnsubscribeError}
import dream_postgres/internal/query/driver_executor.{
  create_unsubscribe_error_reason,
}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}

/// Map a failed unsubscribe of the driver to its client reason. The chain goes on with the result.
///
/// ## Example
///
/// ```gleam
/// listener.ListenerGone
/// |> should
/// |> map_unsubscribe_error()
/// |> be_equal(error.ListenerStopped)
/// |> or_fail_with("Expected ListenerStopped")
/// ```
pub fn map_unsubscribe_error(
  result: MatchResult(UnsubscribeError),
) -> MatchResult(Reason) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(value) -> MatchOk(create_unsubscribe_error_reason(value))
  }
}
