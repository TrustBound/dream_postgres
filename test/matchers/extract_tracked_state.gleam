//// Extracts the transaction status and the aborting error code of a
//// transaction tracker.

import dream_postgres/internal/driver/message.{
  type ServerReport, type TransactionStatus,
}
import dream_postgres/internal/driver/transaction.{
  type TransactionTracker, create_aborting_error, get_transaction_status,
}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}
import gleam/option.{type Option, map}

/// Gives `#(status, code)`: the transaction status, and the SQLSTATE code
/// of the error that aborted the transaction, if one did.
///
/// ```gleam
/// tracker
/// |> should
/// |> extract_tracked_state
/// |> be_equal(#(InFailedTransaction, Some("22012")))
/// |> or_fail_with("Expected the division error")
/// ```
pub fn extract_tracked_state(
  result: MatchResult(TransactionTracker(String)),
) -> MatchResult(#(TransactionStatus, Option(String))) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(tracker) ->
      MatchOk(#(
        get_transaction_status(tracker),
        map(create_aborting_error(tracker), code),
      ))
  }
}

fn code(report: ServerReport(String)) -> String {
  report.code
}
