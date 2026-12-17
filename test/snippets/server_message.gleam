import dream_errors.{type Error}
import dream_postgres/error.{type PostgresError, get_server_error}
import gleam/option.{None, Some}

/// The message of the server for a log line, or a note that the server
/// sent none.
pub fn format_server_message(failure: Error(PostgresError)) -> String {
  case get_server_error(failure) {
    Some(report) -> report.message
    None -> "the server sent no error report"
  }
}
