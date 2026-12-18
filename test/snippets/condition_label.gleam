import dream_postgres/sql_state.{type SqlState, UnlistedCode, get_sql_state_name}

/// The condition name of a SQLSTATE for a log line. An unlisted code gives
/// its code.
pub fn format_condition(sql_state: SqlState) -> String {
  case get_sql_state_name(sql_state) {
    Ok(name) -> name
    Error(UnlistedCode(code:)) -> "unlisted " <> code
  }
}
