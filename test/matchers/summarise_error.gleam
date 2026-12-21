//// A matcher that gives the kind of a client error and its reason in
//// short.

import dream_errors.{type Error, get_cause, get_kind_name}
import dream_postgres/error.{
  type PostgresError, type Reason, CommitRolledBack, RollbackAlsoFailed, Server,
  SqlStatementFailed,
}
import dream_postgres/sql_state.{sql_state_to_string}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}
import gleam/int.{to_string}
import gleam/option.{Some}
import gleam/string.{inspect}

/// Give the kind name of the error, a space, and its reason in short: the
/// SQLSTATE of a server error, `CommitRolledBack` and the SQLSTATE of a
/// rolled back commit, `SqlStatementFailed`, the number of statements
/// that ran and the SQLSTATE of a failed later statement of a `run_sql` call,
/// `RollbackAlsoFailed` with the summary of the step error and the reason
/// of the rollback error, or the reason itself for each other reason.
///
/// ## Example
///
/// ```gleam
/// query("SELECT 1 / 0")
/// |> one(single(codec.int), connection)
/// |> should
/// |> be_error()
/// |> summarise_error()
/// |> be_equal("invalid 22012")
/// |> or_fail_with("Expected a division by zero")
/// ```
pub fn summarise_error(
  result: MatchResult(Error(PostgresError)),
) -> MatchResult(String) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(failure) -> MatchOk(summary(failure))
  }
}

fn summary(failure: Error(PostgresError)) -> String {
  get_kind_name(failure) <> " " <> cause_summary(failure)
}

fn cause_summary(failure: Error(PostgresError)) -> String {
  reason_summary(get_cause(failure).reason)
}

fn reason_summary(reason: Reason) -> String {
  case reason {
    Server(server_error) -> sql_state_to_string(server_error.sql_state)
    CommitRolledBack(cause: Some(server_error)) ->
      "CommitRolledBack " <> sql_state_to_string(server_error.sql_state)
    SqlStatementFailed(statements_run:, server_error:) ->
      "SqlStatementFailed "
      <> to_string(statements_run)
      <> " "
      <> sql_state_to_string(server_error.sql_state)
    RollbackAlsoFailed(step_error:, rollback_error:) ->
      "RollbackAlsoFailed "
      <> summary(step_error)
      <> ", then "
      <> reason_summary(rollback_error.reason)
    _ -> inspect(reason)
  }
}
