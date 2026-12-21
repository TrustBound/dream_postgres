//// Decode the diagnostic fields shared by recorded and live server replies.

import dream_postgres/error.{
  type ServerError, type Severity, DebugSeverity, ErrorSeverity, FatalSeverity,
  InfoSeverity, LogSeverity, NoticeSeverity, PanicSeverity, ServerError,
  UnlistedSeverity, WarningSeverity,
}
import dream_postgres/internal/driver/message.{type ServerReport, ServerReport}
import dream_postgres/sql_state.{parse_sql_state}

/// The server error of a server report.
pub fn report_to_server_error(report: ServerReport(String)) -> ServerError {
  let ServerReport(
    severity:,
    localized_severity:,
    code:,
    message:,
    detail:,
    hint:,
    position:,
    internal_position:,
    internal_query:,
    context:,
    schema:,
    table:,
    column:,
    data_type:,
    constraint:,
    file:,
    line:,
    routine:,
    other_fields:,
  ) = report
  ServerError(
    severity: parse_severity(severity),
    sql_state: parse_sql_state(code),
    message:,
    detail:,
    hint:,
    position:,
    internal_position:,
    internal_query:,
    context:,
    schema:,
    table:,
    column:,
    data_type:,
    constraint:,
    file:,
    line:,
    routine:,
    localized_severity:,
    other_fields:,
  )
}

/// The severity of the `V` field of a report.
pub fn parse_severity(name: String) -> Severity {
  case name {
    "ERROR" -> ErrorSeverity
    "FATAL" -> FatalSeverity
    "PANIC" -> PanicSeverity
    "WARNING" -> WarningSeverity
    "NOTICE" -> NoticeSeverity
    "DEBUG" -> DebugSeverity
    "INFO" -> InfoSeverity
    "LOG" -> LogSeverity
    other -> UnlistedSeverity(other)
  }
}
