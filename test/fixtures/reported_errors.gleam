//// Expected public errors for three known PostgreSQL diagnostics.
//// These values are independent of the client's report decoder.

import dream_postgres/error.{
  type ServerError, type Severity, ErrorSeverity, FatalSeverity, ServerError,
}
import dream_postgres/sql_state.{AdminShutdown, DivisionByZero, UniqueViolation}
import gleam/option.{None, Some}

/// PostgreSQL stopped this session at an administrator's request.
pub fn shutdown_error() -> ServerError {
  ServerError(
    severity: FatalSeverity,
    sql_state: AdminShutdown,
    message: "terminating connection due to administrator command",
    localized_severity: "FATAL",
    detail: None,
    hint: None,
    position: None,
    internal_position: None,
    internal_query: None,
    context: None,
    schema: None,
    table: None,
    column: None,
    data_type: None,
    constraint: None,
    file: None,
    line: None,
    routine: None,
    other_fields: [],
  )
}

/// A failed arithmetic operation that aborts a transaction.
pub fn division_error() -> ServerError {
  ServerError(
    ..shutdown_error(),
    severity: ErrorSeverity,
    sql_state: DivisionByZero,
    message: "division by zero",
    localized_severity: "ERROR",
  )
}

/// The example collision on a unique email address.
pub fn duplicate_error(severity: Severity) -> ServerError {
  ServerError(
    severity:,
    localized_severity: "FEHLER",
    sql_state: UniqueViolation,
    message: "duplicate key value violates unique constraint",
    detail: Some("Key (email)=(a@b) already exists."),
    hint: Some("a hint"),
    position: Some(8),
    internal_position: Some(3),
    internal_query: Some("select 1"),
    context: Some("SQL function"),
    schema: Some("public"),
    table: Some("users"),
    column: Some("email"),
    data_type: Some("text"),
    constraint: Some("users_email_key"),
    file: Some("nbtinsert.c"),
    line: Some(666),
    routine: Some("_bt_check_unique"),
    other_fields: [#(90, "a field of a newer server")],
  )
}
