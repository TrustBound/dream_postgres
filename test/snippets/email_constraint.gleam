import dream_errors.{type Error}
import dream_postgres/error.{type PostgresError, get_constraint_name}
import gleam/option.{Some}

/// True when the unique key on the email of a user refused the change.
pub fn is_email_key_violated(failure: Error(PostgresError)) -> Bool {
  get_constraint_name(failure) == Some("users_email_key")
}
