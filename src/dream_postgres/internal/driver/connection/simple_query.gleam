//// The caller's side of the Simple Query protocol.

import dream_postgres/internal/driver/connection/call.{type Connection, request}
import dream_postgres/internal/driver/connection/outcome.{type Outcome}
import dream_postgres/internal/driver/connection/process_message.{
  FixedStatementSimpleQueryRequest, SimpleQueryRequest,
}
import dream_postgres/internal/driver/connection/request_failure.{
  type FixedStatementError, type SimpleQueryError, FixedStatementFailed,
  SimpleQueryRequestFailed,
}
import dream_postgres/internal/driver/connection/statement.{type Statement}
import dream_postgres/internal/driver/connection/tracing.{
  simple_query_ending, traced,
}
import dream_postgres/internal/driver/deadline.{type RequestDeadline}
import dream_postgres/internal/driver/fixed_statement.{
  type FixedStatement, health_check, rollback,
}

/// Runs a simple query: one or more SQL statements in one Query message, for example
/// `BEGIN`, `COMMIT` or several statements at once. Cells come in text.
///
/// ## Parameters
///
/// - `connection`: the connection
/// - `sql`: the simple query
/// - `deadline`: how long the request may take: `Within(milliseconds)`, or
///   `Unbounded` to wait until the server answers
///
/// ## Returns
///
/// - `Ok(outcomes)`: one outcome for each statement, in order
/// - `Error(SimpleQueryRefused(report, status))`: the server refused the first
///   statement, so none ran
/// - `Error(SimpleQueryFailed(completed, report, status))`: a later statement
///   failed, after the ones in `completed` ran
/// - `Error(SimpleQueryCopyRefused(completed))`: a statement is a COPY
/// - `Error(SimpleQueryUnencodable(error))`: the simple query cannot be written
/// - `Error(SimpleQueryNotConnected(error))`: a supervised process has not
///   connected yet
/// - `Error(SimpleQueryRequestFailed(failure))`: the request failed on its
///   connection
pub fn run_simple_query(
  connection: Connection(text),
  statement: Statement(text),
  deadline: RequestDeadline,
) -> Result(List(Outcome(text)), SimpleQueryError(text)) {
  // A simple query is not parameterized, so its SQL may hold values: it is not
  // recorded (OTel semantic conventions at commit 7c8eb86d04,
  // docs/db/database-spans.md note 15: "Non-parameterized query text SHOULD NOT
  // be collected by default unless there is sanitization"). A span text is
  // the caller's sanitized form, so the span records it (see `span_text`).
  use <-
    traced(connection, statement, statement.span_text, _, simple_query_ending)
  run_simple_query_without_span(connection, statement.sql, deadline)
}

/// Rolls back the transaction that a connection was left in: runs the
/// fixed statement `rollback`, from a pool member's own process, with the
/// simple query protocol and no span.
///
/// ## Parameters
///
/// - `connection`: the connection
/// - `deadline`: how long the request may take: `Within(milliseconds)`, or
///   `Unbounded` to wait until the server answers
///
/// ## Returns
///
/// - `Ok(outcomes)`: the one outcome of the statement
/// - `Error(FixedStatementRefused(report, status))`: the server refused it
/// - `Error(FixedStatementAnswerUnexpected)`: the server answered with a
///   COPY, or with an error after a result
/// - `Error(FixedStatementNotConnected(error))`: a supervised process has
///   not connected yet
/// - `Error(FixedStatementFailed(failure))`: the request failed on its
///   connection
pub fn roll_back_transaction(
  connection: Connection(text),
  deadline: RequestDeadline,
) -> Result(List(Outcome(text)), FixedStatementError(text)) {
  run_fixed_statement_simple_query(connection, rollback, deadline)
}

/// Checks that an idle connection still works: runs the fixed statement
/// `health_check`, from a pool member's own process, with the simple query
/// protocol and no span.
///
/// ## Parameters
///
/// - `connection`: the connection
/// - `deadline`: how long the request may take: `Within(milliseconds)`, or
///   `Unbounded` to wait until the server answers
///
/// ## Returns
///
/// - `Ok(outcomes)`: the one outcome of the statement
/// - `Error(FixedStatementRefused(report, status))`: the server refused it
/// - `Error(FixedStatementAnswerUnexpected)`: the server answered with a
///   COPY, or with an error after a result
/// - `Error(FixedStatementNotConnected(error))`: a supervised process has
///   not connected yet
/// - `Error(FixedStatementFailed(failure))`: the request failed on its
///   connection
pub fn check_connection_works(
  connection: Connection(text),
  deadline: RequestDeadline,
) -> Result(List(Outcome(text)), FixedStatementError(text)) {
  run_fixed_statement_simple_query(connection, health_check, deadline)
}

/// Runs a fixed statement with the simple query protocol.
fn run_fixed_statement_simple_query(
  connection: Connection(text),
  sql: FixedStatement,
  deadline: RequestDeadline,
) -> Result(List(Outcome(text)), FixedStatementError(text)) {
  request(
    connection,
    FixedStatementSimpleQueryRequest(sql, _),
    deadline,
    FixedStatementFailed,
  )
}

/// Runs a listener's LISTEN or UNLISTEN, from the listener's own process,
/// with no span. The statement holds the caller's channel, so it is not a
/// fixed statement of the closed set, and its encoding stays
/// checked.
///
/// ## Parameters
///
/// - `connection`: the connection
/// - `sql`: the LISTEN or UNLISTEN
/// - `deadline`: how long the request may take: `Within(milliseconds)`, or
///   `Unbounded` to wait until the server answers
///
/// ## Returns
///
/// The result of `run_simple_query`, with the same errors.
pub fn run_listener_simple_query(
  connection: Connection(text),
  sql: text,
  deadline: RequestDeadline,
) -> Result(List(Outcome(text)), SimpleQueryError(text)) {
  run_simple_query_without_span(connection, sql, deadline)
}

fn run_simple_query_without_span(
  connection: Connection(text),
  sql: text,
  deadline: RequestDeadline,
) -> Result(List(Outcome(text)), SimpleQueryError(text)) {
  request(
    connection,
    SimpleQueryRequest(sql, _),
    deadline,
    SimpleQueryRequestFailed,
  )
}
