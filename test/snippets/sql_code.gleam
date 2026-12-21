import dream_postgres/sql_state.{parse_sql_state, sql_state_to_string}

/// Keep the server code even if the client has no name for it yet.
pub fn format_sql_code(code: String) -> String {
  parse_sql_state(code) |> sql_state_to_string
}
