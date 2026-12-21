//// The span of a request: its target, its ending, and the text of its failures.

import dream_postgres/internal/driver/connection/call.{type Connection}
import dream_postgres/internal/driver/connection/copy_exchange.{type CopyDone}
import dream_postgres/internal/driver/connection/event.{
  ConnectionLost, ProtocolViolation, ServerEndedConnection,
}
import dream_postgres/internal/driver/connection/outcome.{type Outcome}
import dream_postgres/internal/driver/connection/process_message.{type Prepared}
import dream_postgres/internal/driver/connection/request_failure.{
  type CopyError, type PrepareError, type RequestFailure, type RunError,
  type SimpleQueryError, AppFailed, ConnectionEnded, ConnectionProcessDown,
  CopyFailed, CopyNotConnected, CopyNotStarted, CopyRefused, CopyUnencodable,
  DeadlinePassed, PrepareFailed, PrepareNotConnected, PrepareRefused,
  PrepareUnencodable, RunCopyRefused, RunFailed, RunNotConnected, RunRefused,
  RunStatementChanged, RunUnencodable, SimpleQueryCopyRefused, SimpleQueryFailed,
  SimpleQueryNotConnected, SimpleQueryRefused, SimpleQueryRequestFailed,
  SimpleQueryUnencodable,
}
import dream_postgres/internal/driver/connection/settings.{type ConnectionConfig}
import dream_postgres/internal/driver/connection/statement.{type Statement}
import dream_postgres/internal/driver/login/login_config.{database}
import dream_postgres/internal/driver/message.{type ServerReport}
import dream_postgres/internal/driver/trace.{
  type SpanEnd, type SpanTarget, Failed, SpanQuery, SpanTarget, Worked, end,
  get_last_warning_code, get_operation_of_tag, start,
}
import dream_postgres/internal/driver/transport.{host, port}
import gleam/list.{flat_map, map}
import gleam/option.{type Option, None, Some}

pub fn span_target(config: ConnectionConfig(text)) -> SpanTarget {
  let address = config.transport.address
  SpanTarget(
    database: database(config.login),
    host: host(address),
    port: port(address),
  )
}

/// Runs the request of a statement inside its span. The span starts and
/// ends in the caller's process, on every answer. A caller that is killed
/// during the call leaves its span unended: the span is not exported, as
/// for any span of a process that ends before it ends its span.
pub fn traced(
  statement: Statement(text),
  text: Option(String),
  work: fn() -> Result(value, error),
  connection: Connection(text),
  run ending: fn(Result(value, error)) -> SpanEnd,
) -> Result(value, error) {
  let span =
    start(connection.span_target, SpanQuery(summary: statement.name, text:))
  let result = work()
  end(span, ending(result))
  result
}

pub fn create_prepare_ending(
  result: Result(Prepared(text), PrepareError(text)),
) -> SpanEnd {
  case result {
    Ok(prepared) -> Worked(operation: None, warning_code: prepared.warning_code)
    Error(error) ->
      create_failed_ending(
        format_prepare_error_name(error),
        create_prepare_report(error),
      )
  }
}

pub fn create_outcome_ending(
  result: Result(Outcome(text), RunError(text)),
) -> SpanEnd {
  case result {
    Ok(outcome) -> create_worked_ending(outcome)
    Error(error) ->
      create_failed_ending(run_error_name(error), run_report(error))
  }
}

/// A simple query names its operation only when it ran exactly one statement.
pub fn create_simple_query_ending(
  result: Result(List(Outcome(text)), SimpleQueryError(text)),
) -> SpanEnd {
  case result {
    Ok([outcome]) -> create_worked_ending(outcome)
    Ok(several_or_none) ->
      Worked(operation: None, warning_code: get_warning_code(several_or_none))
    Error(error) ->
      create_failed_ending(
        format_simple_query_error_name(error),
        create_simple_query_report(error),
      )
  }
}

/// The server confirmed the COPY with its CopyInResponse or
/// CopyOutResponse, and ends it with the tag `COPY`.
pub fn copy_ending(
  result: Result(CopyDone(value), CopyError(reason, text)),
) -> SpanEnd {
  case result {
    Ok(done) -> Worked(operation: Some("COPY"), warning_code: done.warning_code)
    Error(error) ->
      create_failed_ending(copy_error_name(error), copy_report(error))
  }
}

fn create_worked_ending(outcome: Outcome(text)) -> SpanEnd {
  Worked(
    operation: Some(get_operation_of_tag(outcome.result.tag)),
    warning_code: get_warning_code([outcome]),
  )
}

/// The last warning code of the notices of the outcomes, in order.
fn get_warning_code(outcomes: List(Outcome(text))) -> Option(String) {
  outcomes
  |> flat_map(get_notices)
  |> map(get_notice_code)
  |> get_last_warning_code
}

/// `error.type` is the server's SQLSTATE when there is one, else the
/// error's name (OTel semantic conventions at commit 7c8eb86d04,
/// docs/db/database-spans.md note 9: `error.type` "SHOULD match the
/// `db.response.status_code` returned by the database or the client
/// library, or the canonical name of exception that occurred").
fn create_failed_ending(
  name: String,
  report: Option(ServerReport(text)),
) -> SpanEnd {
  case report {
    Some(report) ->
      Failed(error_type: report.code, status_code: Some(report.code))
    None -> Failed(error_type: name, status_code: None)
  }
}

/// The name of a request failure: its constructor's name.
/// A failure of an ended connection is named by the case of its end.
fn format_failure_name(failure: RequestFailure(text)) -> String {
  case failure {
    ConnectionProcessDown -> "ConnectionProcessDown"
    DeadlinePassed(..) -> "DeadlinePassed"
    ConnectionEnded(ConnectionLost(..)) -> "ConnectionLost"
    ConnectionEnded(ServerEndedConnection(..)) -> "ServerEndedConnection"
    ConnectionEnded(ProtocolViolation(..)) -> "ProtocolViolation"
  }
}

fn create_failure_report(
  failure: RequestFailure(text),
) -> Option(ServerReport(text)) {
  case failure {
    ConnectionEnded(ServerEndedConnection(report:)) -> Some(report)
    ConnectionProcessDown
    | DeadlinePassed(..)
    | ConnectionEnded(ConnectionLost(..))
    | ConnectionEnded(ProtocolViolation(..)) -> None
  }
}

/// The name of a prepare error: its constructor's name, or the name of the
/// request failure that it holds.
fn format_prepare_error_name(error: PrepareError(text)) -> String {
  case error {
    PrepareFailed(failure) -> format_failure_name(failure)
    PrepareNotConnected(..) -> "PrepareNotConnected"
    PrepareUnencodable(..) -> "PrepareUnencodable"
    PrepareRefused(..) -> "PrepareRefused"
  }
}

fn create_prepare_report(
  error: PrepareError(text),
) -> Option(ServerReport(text)) {
  case error {
    PrepareFailed(failure) -> create_failure_report(failure)
    PrepareRefused(report:, ..) -> Some(report)
    PrepareNotConnected(..) | PrepareUnencodable(..) -> None
  }
}

/// The name of a run error: its constructor's name, or the name of the
/// request failure that it holds.
fn run_error_name(error: RunError(text)) -> String {
  case error {
    RunFailed(failure) -> format_failure_name(failure)
    RunNotConnected(..) -> "RunNotConnected"
    RunUnencodable(..) -> "RunUnencodable"
    RunRefused(..) -> "RunRefused"
    RunCopyRefused -> "RunCopyRefused"
    RunStatementChanged(..) -> "RunStatementChanged"
  }
}

fn run_report(error: RunError(text)) -> Option(ServerReport(text)) {
  case error {
    RunFailed(failure) -> create_failure_report(failure)
    RunRefused(report:, ..) -> Some(report)
    RunNotConnected(..)
    | RunUnencodable(..)
    | RunCopyRefused
    | RunStatementChanged(..) -> None
  }
}

/// The name of a simple query error: its constructor's name, or the name of the
/// request failure that it holds.
fn format_simple_query_error_name(error: SimpleQueryError(text)) -> String {
  case error {
    SimpleQueryRequestFailed(failure) -> format_failure_name(failure)
    SimpleQueryNotConnected(..) -> "SimpleQueryNotConnected"
    SimpleQueryUnencodable(..) -> "SimpleQueryUnencodable"
    SimpleQueryRefused(..) -> "SimpleQueryRefused"
    SimpleQueryFailed(..) -> "SimpleQueryFailed"
    SimpleQueryCopyRefused(..) -> "SimpleQueryCopyRefused"
  }
}

fn create_simple_query_report(
  error: SimpleQueryError(text),
) -> Option(ServerReport(text)) {
  case error {
    SimpleQueryRequestFailed(failure) -> create_failure_report(failure)
    SimpleQueryRefused(report:, ..) | SimpleQueryFailed(report:, ..) ->
      Some(report)
    SimpleQueryNotConnected(..)
    | SimpleQueryUnencodable(..)
    | SimpleQueryCopyRefused(..) -> None
  }
}

/// The name of a COPY error: its constructor's name, or the name of the
/// request failure that it holds.
fn copy_error_name(error: CopyError(reason, text)) -> String {
  case error {
    AppFailed(..) -> "AppFailed"
    CopyFailed(failure) -> format_failure_name(failure)
    CopyNotConnected(..) -> "CopyNotConnected"
    CopyUnencodable(..) -> "CopyUnencodable"
    CopyRefused(..) -> "CopyRefused"
    CopyNotStarted(..) -> "CopyNotStarted"
  }
}

fn copy_report(error: CopyError(reason, text)) -> Option(ServerReport(text)) {
  case error {
    CopyFailed(failure) -> create_failure_report(failure)
    CopyRefused(report:, ..) -> Some(report)
    AppFailed(..)
    | CopyNotConnected(..)
    | CopyUnencodable(..)
    | CopyNotStarted(..) -> None
  }
}

fn get_notices(outcome: Outcome(text)) {
  outcome.notices
}

fn get_notice_code(notice: ServerReport(text)) {
  notice.code
}
