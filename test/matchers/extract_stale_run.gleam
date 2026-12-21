//// Extracts the answer of the run after a prepare from the cache after a
//// schema change.

import dream_postgres/raw.{type StatementDescription}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}
import driver/server_prepare.{type StaleOutcome}

/// Gives the answer of the run.
///
/// ```gleam
/// prepare_and_run_after_change(port, "ALTER TABLE t DROP COLUMN c")
/// |> should
/// |> be_ok
/// |> extract_stale_run
/// |> extract_description_columns
/// |> extract_column_names
/// |> be_equal(["a", "b"])
/// |> or_fail_with("Expected the new columns")
/// ```
pub fn extract_stale_run(
  result: MatchResult(StaleOutcome),
) -> MatchResult(StatementDescription(String)) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(outcome) -> MatchOk(outcome.ran)
  }
}
