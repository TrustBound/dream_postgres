//// Failures with an error report of the server, for the tests of the
//// examples of the readers.

import dream_errors.{type Error}
import dream_postgres/error.{
  type PostgresError, Server, ServerError, postgres_error_to_dream_error,
}
import dream_postgres/sql_state.{NotNullViolation, UniqueViolation}
import fixtures/postgres_failure.{with_reason}
import fixtures/server_error.{with_sql_state}
import gleam/option.{None, Some}

/// The failure of an insert that the unique key `users_email_key` refused.
pub fn unique_email_failure() -> Error(PostgresError) {
  with_sql_state(UniqueViolation, Some("users_email_key"))
  |> Server
  |> with_reason
  |> postgres_error_to_dream_error
}

/// The failure of an insert with no value for the column `email` of the
/// table `users`.
pub fn missing_column_failure() -> Error(PostgresError) {
  ServerError(
    ..with_sql_state(NotNullViolation, None),
    table: Some("users"),
    column: Some("email"),
  )
  |> Server
  |> with_reason
  |> postgres_error_to_dream_error
}
