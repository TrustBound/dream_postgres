//// The caller's side of the Extended Query protocol: Parse and Describe, then
//// Bind and Execute.

import dream_postgres/internal/driver/connection/call.{
  type Connection, prepare_request, request, run_request,
}
import dream_postgres/internal/driver/connection/outcome.{type Outcome}
import dream_postgres/internal/driver/connection/process_message.{
  type Prepared, CachedDescription, FixedStatementRunRequest, ServerDescription,
}
import dream_postgres/internal/driver/connection/request_failure.{
  type FixedStatementError, type PrepareError, type RunError,
  FixedStatementFailed, PrepareFailed, RunFailed,
}
import dream_postgres/internal/driver/connection/statement.{
  type Statement, set_recorded_text,
}
import dream_postgres/internal/driver/connection/tracing.{
  create_outcome_ending, create_prepare_ending, traced,
}
import dream_postgres/internal/driver/deadline.{type RequestDeadline}
import dream_postgres/internal/driver/fixed_statement.{
  type FixedStatement, built_in_types_load, type_lookup,
}
import dream_postgres/internal/driver/message.{type Format}
import dream_postgres/raw.{type Cell, type StatementDescription}
import gleam/result.{map}

/// Prepares a statement and describes it, before any run. A statement
/// that the cache holds is answered from the cache, with no round trip.
/// That description can be stale: after a schema change that changes the
/// statement's result columns, such as `ALTER TABLE ... ALTER COLUMN
/// TYPE` or `DROP COLUMN`, it still shows the old columns, and a run of
/// the statement gives `RunStatementChanged` with the new description.
/// `describe_current` always asks the server.
///
/// ## Parameters
///
/// - `connection`: the connection
/// - `sql`: the statement
/// - `deadline`: how long the request may take: `Within(milliseconds)`, or
///   `Unbounded` to wait until the server answers
///
/// ## Returns
///
/// - `Ok(StatementDescription)`: the parameter types and the result columns
/// - `Error(PrepareRefused(report, status))`: the server refused it
/// - `Error(PrepareUnencodable(error))`: the SQL cannot be written
/// - `Error(PrepareNotConnected(error))`: a supervised process has not
///   connected yet
/// - `Error(PrepareFailed(failure))`: the request failed on its connection
pub fn prepare(
  statement: Statement(text),
  deadline: RequestDeadline,
  connection: Connection(text),
) -> Result(StatementDescription(text), PrepareError(text)) {
  {
    use <-
      traced(
        statement,
        set_recorded_text(statement, connection.session_text),
        _,
        connection,
        run: create_prepare_ending,
      )
    request(
      prepare_request(statement.sql, CachedDescription, _),
      deadline,
      connection,
      run: PrepareFailed,
    )
  }
  |> map(get_description)
}

/// Prepares a statement and gives the server's description of it now. A
/// statement that the cache holds is closed and prepared again under a
/// new name, in one round trip, and the cache keeps the new description
/// for the next run. A Describe of the cached statement cannot give it:
/// after a change of the result columns the server refuses that Describe
/// with 0A000, "cached plan must not change result type" (checked on
/// PostgreSQL 16 and 19).
///
/// ## Parameters
///
/// - `connection`: the connection
/// - `sql`: the statement
/// - `deadline`: how long the request may take: `Within(milliseconds)`, or
///   `Unbounded` to wait until the server answers
///
/// ## Returns
///
/// - `Ok(StatementDescription)`: the parameter types and the result
///   columns, as the server describes them now
/// - `Error(PrepareRefused(report, status))`: the server refused it
/// - `Error(PrepareUnencodable(error))`: the SQL cannot be written
/// - `Error(PrepareNotConnected(error))`: a supervised process has not
///   connected yet
/// - `Error(PrepareFailed(failure))`: the request failed on its connection
pub fn load_current_type(
  statement: Statement(text),
  deadline: RequestDeadline,
  connection: Connection(text),
) -> Result(StatementDescription(text), PrepareError(text)) {
  {
    use <-
      traced(
        statement,
        set_recorded_text(statement, connection.session_text),
        _,
        connection,
        run: create_prepare_ending,
      )
    request(
      prepare_request(statement.sql, ServerDescription, _),
      deadline,
      connection,
      run: PrepareFailed,
    )
  }
  |> map(get_description)
}

/// Runs a statement with its parameters. Each cell carries its own format.
///
/// ## Parameters
///
/// - `connection`: the connection
/// - `sql`: the statement
/// - `parameters`: one cell for each parameter
/// - `result_formats`: the format of the result columns: none for text,
///   one for all, or one for each column
/// - `deadline`: how long the request may take: `Within(milliseconds)`, or
///   `Unbounded` to wait until the server answers
///
/// ## Returns
///
/// - `Ok(Outcome)`: the columns, the rows of cells, the tag and the count
/// - `Error(RunRefused(report, status))`: the server refused it
/// - `Error(RunCopyRefused)`: the statement is a COPY
/// - `Error(RunStatementChanged(description))`: the statement changed on
///   the server since the driver cached it, and did not run
/// - `Error(RunUnencodable(error))`: the SQL or a parameter cannot be
///   written
/// - `Error(RunNotConnected(error))`: a supervised process has not
///   connected yet
/// - `Error(RunFailed(failure))`: the request failed on its connection
pub fn run(
  statement: Statement(text),
  parameters: List(Cell),
  result_formats: List(Format),
  deadline: RequestDeadline,
  connection: Connection(text),
) -> Result(Outcome(text), RunError(text)) {
  use <-
    traced(
      statement,
      set_recorded_text(statement, connection.session_text),
      _,
      connection,
      run: create_outcome_ending,
    )
  run_without_span(
    statement.sql,
    parameters,
    result_formats,
    deadline,
    connection,
  )
}

/// Loads the built-in types: runs the fixed statement
/// `built_in_types_load`, from the driver's own processes, with no span. A
/// span records a call that the app made; a statement of the driver's own
/// has no caller span to nest under. It runs on the unnamed statement in
/// one round trip, with text results, and never enters the statement
/// cache.
///
/// ## Parameters
///
/// - `connection`: the connection
/// - `deadline`: how long the request may take: `Within(milliseconds)`, or
///   `Unbounded` to wait until the server answers
///
/// ## Returns
///
/// - `Ok(Outcome)`: the columns, the rows of cells, the tag and the count
/// - `Error(FixedStatementRefused(report, status))`: the server refused it
/// - `Error(FixedStatementAnswerUnexpected)`: the server answered with a
///   COPY
/// - `Error(FixedStatementNotConnected(error))`: a supervised process has
///   not connected yet
/// - `Error(FixedStatementFailed(failure))`: the request failed on its
///   connection
pub fn load_built_in_types(
  deadline: RequestDeadline,
  connection: Connection(text),
) -> Result(Outcome(text), FixedStatementError(text)) {
  run_fixed_statement(built_in_types_load, [], deadline, connection)
}

/// Looks up one type and the types it is made of: runs the fixed statement
/// `type_lookup` on this connection, in its transaction when it has one, as
/// `load_built_in_types` does.
///
/// ## Parameters
///
/// - `connection`: the connection
/// - `type_id`: the type OID
/// - `deadline`: how long the request may take: `Within(milliseconds)`, or
///   `Unbounded` to wait until the server answers
///
/// ## Returns
///
/// - `Ok(Outcome)`: the columns, the rows of cells, the tag and the count; no
///   row when the server has no type with this OID
/// - `Error(FixedStatementRefused(report, status))`: the server refused it
/// - `Error(FixedStatementAnswerUnexpected)`: the server answered with a
///   COPY
/// - `Error(FixedStatementNotConnected(error))`: a supervised process has
///   not connected yet
/// - `Error(FixedStatementFailed(failure))`: the request failed on its
///   connection
pub fn find_type(
  type_id: Int,
  deadline: RequestDeadline,
  connection: Connection(text),
) -> Result(Outcome(text), FixedStatementError(text)) {
  run_fixed_statement(type_lookup, [type_id], deadline, connection)
}

fn run_fixed_statement(
  sql: FixedStatement,
  parameters: List(Int),
  deadline: RequestDeadline,
  connection: Connection(text),
) -> Result(Outcome(text), FixedStatementError(text)) {
  request(
    FixedStatementRunRequest(sql, parameters, _),
    deadline,
    connection,
    run: FixedStatementFailed,
  )
}

fn run_without_span(
  sql: text,
  parameters: List(Cell),
  result_formats: List(Format),
  deadline: RequestDeadline,
  connection: Connection(text),
) -> Result(Outcome(text), RunError(text)) {
  request(
    run_request(sql, parameters, result_formats, _),
    deadline,
    connection,
    run: RunFailed,
  )
}

fn get_description(prepared: Prepared(text)) {
  prepared.description
}
