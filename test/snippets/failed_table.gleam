import dream_errors.{type Error}
import dream_postgres/error.{type PostgresError, get_table_name}
import gleam/option.{unwrap}

/// The table that a failure names, for a log line.
pub fn format_failed_table(failure: Error(PostgresError)) -> String {
  unwrap(get_table_name(failure), "no table")
}
