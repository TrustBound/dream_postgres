import dream_errors.{type Error}
import dream_postgres/error.{
  type PostgresError, get_constraint_name, get_sql_state,
}
import dream_postgres/sql_state.{UniqueViolation}
import gleam/option.{Some}

/// True when the failure is a clash on the unique email of the users
/// table.
pub fn is_email_taken(failure: Error(PostgresError)) -> Bool {
  get_sql_state(failure) == Some(UniqueViolation)
  && get_constraint_name(failure) == Some("users_email_key")
}
