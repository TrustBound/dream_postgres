//// The wording of the parts of an error message that depend on plain values: a
//// column, a timeout, and the statements that ran.

import gleam/int.{to_string}

pub fn format_column_text(position: Int, name: String) -> String {
  "column " <> to_string(position) <> " (" <> name <> ")"
}

pub fn format_timeout_message(stopped_on_server: Bool) -> String {
  case stopped_on_server {
    True -> "the query did not finish in time"
    False ->
      "the query did not finish in time, and the server did not confirm that it stopped"
  }
}

pub fn format_statements_run_text(statements_run: Int) -> String {
  case statements_run {
    0 -> ""
    _ ->
      "; the SQL ran "
      <> to_string(statements_run)
      <> " of its statements before it, and outside a transaction they are committed"
  }
}

pub fn format_statement_ran_text(statement_ran: Bool) -> String {
  case statement_ran {
    True ->
      "; the statement ran to its end, and outside a transaction it is committed"
    False -> ""
  }
}
