//// The Simple Query protocol: one Query message, and the results of each of its
//// statements.

import dream_postgres/internal/driver/fixed_statement.{
  type FixedStatement, format_query_message,
}
import dream_postgres/internal/driver/message.{
  type BackendMessage, type TransactionStatus, Query,
}
import dream_postgres/internal/driver/query/extended_query.{to_step}
import dream_postgres/internal/driver/query/machine.{
  type Machine, ColumnFormats, SimpleProtocol, handle_result, new_machine,
  outcome,
}
import dream_postgres/internal/driver/query/receive.{receive}
import dream_postgres/internal/driver/query/step.{
  type FixedStatementStart, type Outcome, type SimpleQueryFailure, type Start,
  type StatementResult, type Step, type UnexpectedMessage,
  AwaitingStatementResult, FixedStatementStart, SimpleQueryFailure, Start,
}
import gleam/list.{reverse}
import gleam/result.{map, map_error}

/// The state of a simple query step.
pub opaque type SimpleQueryState(text) {
  SimpleQueryState(machine: Machine(text))
}

/// Starts a simple query: one Query message that holds one or more SQL
/// statements.
///
/// ## Parameters
///
/// - `sql`: the SQL statements
///
/// ## Returns
///
/// The messages to send and the state for `step_simple_query`.
pub fn start_simple_query(sql: text) -> Start(SimpleQueryState(text), text) {
  Start(messages: [Query(sql)], state: simple_query_state())
}

/// Starts to run a fixed statement with the simple query
/// protocol, as `start_simple_query`.
///
/// ## Parameters
///
/// - `sql`: the fixed statement
///
/// ## Returns
///
/// The bytes to send and the state for `step_simple_query`.
pub fn start_fixed_statement_simple_query(
  sql: FixedStatement,
) -> FixedStatementStart(SimpleQueryState(text)) {
  FixedStatementStart(
    bytes: format_query_message(sql),
    state: simple_query_state(),
  )
}

/// Reads one message from the server in a simple query step. The outcome
/// has one result for each statement, in order, with each cell in the
/// format that its RowDescription gives (text, except for a `FETCH` from a
/// binary cursor). An empty simple query, with only spaces or comments, gets an
/// EmptyQueryResponse and gives no results. After an error, the results of
/// the statements before it come with the failure.
///
/// ## Parameters
///
/// - `state`: the state from `start_simple_query` or from the last step
/// - `message`: the message from the server
///
/// ## Returns
///
/// - `Ok(step)`: what to do next, or the outcome with the result of each
///   statement
/// - `Error(UnexpectedMessage)`: the protocol does not allow the message
///   here
pub fn handle_simple_query(
  state: SimpleQueryState(text),
  message: BackendMessage(text),
) -> Result(
  Step(
    SimpleQueryState(text),
    Outcome(List(StatementResult(text)), SimpleQueryFailure(text), text),
    text,
  ),
  UnexpectedMessage(text),
) {
  receive(state.machine, message)
  |> map(to_step(_, SimpleQueryState, simple_query_outcome))
}

fn simple_query_state() -> SimpleQueryState(text) {
  new_machine(SimpleProtocol, AwaitingStatementResult, [], ColumnFormats([]))
  |> SimpleQueryState
}

fn simple_query_outcome(
  machine: Machine(text),
  status: TransactionStatus,
) -> Outcome(List(StatementResult(text)), SimpleQueryFailure(text), text) {
  let completed = reverse(machine.results)
  handle_result(machine, completed)
  |> map_error(SimpleQueryFailure(completed, _))
  |> outcome(machine, status, _)
}
