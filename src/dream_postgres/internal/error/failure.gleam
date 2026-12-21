//// The `Error(PostgresError)` of a failure, with the name and the SQL of
//// the query that failed, if there is one.

import dream_errors.{type Error, get_message}
import dream_postgres/error.{
  type PostgresError, type Reason, postgres_error_to_dream_error,
}
import gleam/option.{type Option, None}

pub fn failure(
  query_name: Option(String),
  sql: Option(String),
  reason: Reason,
) -> Error(PostgresError) {
  error.PostgresError(query_name:, sql:, reason:)
  |> postgres_error_to_dream_error
}

/// The failure of a call that has no query, such as a bad config.
pub fn create_queryless_failure(reason: Reason) -> Error(PostgresError) {
  failure(None, None, reason)
}

/// Format a codec error without adding the name of a query.
pub fn format_reason_message(reason: Reason) -> String {
  create_queryless_failure(reason) |> get_message
}
