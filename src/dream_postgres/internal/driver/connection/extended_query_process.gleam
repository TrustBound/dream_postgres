//// The answer of the process to a caller when a step of the Extended Query
//// protocol ends.

import dream_postgres/internal/driver/connection/notices.{
  get_pending, handle_step, plain_outcome,
}
import dream_postgres/internal/driver/connection/outcome.{type Outcome}
import dream_postgres/internal/driver/connection/process_message.{
  type Prepared, type StatementRequest, PrepareStatement, Prepared, RunStatement,
}
import dream_postgres/internal/driver/connection/reply.{type ReplyTo, reply}
import dream_postgres/internal/driver/connection/request_failure.{
  type FixedStatementError, type PrepareError, type RunError,
  FixedStatementAnswerUnexpected, FixedStatementRefused, PrepareRefused,
  RunCopyRefused, RunRefused,
}
import dream_postgres/internal/driver/connection/state.{
  type Finisher, type State, State,
}
import dream_postgres/internal/driver/message.{
  type ServerReport, type TransactionStatus,
}
import dream_postgres/internal/driver/query/step.{
  type Failure, type StatementResult, CopyNotSupported, ServerError,
} as query_step
import dream_postgres/internal/driver/transaction.{
  type TransactionTracker, apply_step, track,
}
import dream_postgres/raw.{type StatementDescription}
import gleam/option.{from_result}
import gleam/result.{map_error}

pub fn prepare_finisher(
  reply_to: ReplyTo(Result(Prepared(text), PrepareError(text))),
) -> Finisher(
  query_step.Outcome(StatementDescription(text), ServerReport(text), text),
  text,
) {
  fn(state, _socket, outcome) {
    handle_prepare_answer(state, outcome, reply_to)
  }
}

pub fn run_finisher(
  reply_to: ReplyTo(Result(Outcome(text), RunError(text))),
) -> Finisher(
  query_step.Outcome(StatementResult(text), Failure(text), text),
  text,
) {
  fn(state, _socket, outcome) {
    handle_run_answer(state, outcome, reply_to, run_failure)
  }
}

pub fn fixed_statement_run_finisher(
  reply_to: ReplyTo(Result(Outcome(text), FixedStatementError(text))),
) -> Finisher(
  query_step.Outcome(StatementResult(text), Failure(text), text),
  text,
) {
  fn(state, _socket, outcome) {
    handle_run_answer(
      state,
      outcome,
      reply_to,
      create_fixed_statement_run_failure,
    )
  }
}

/// A prepare fails only with the server's error.
pub fn handle_prepare(
  tracker: TransactionTracker(text),
  outcome: query_step.Outcome(
    StatementDescription(text),
    ServerReport(text),
    text,
  ),
) -> TransactionTracker(text) {
  track(
    tracker,
    outcome.status,
    from_result(create_result_error(outcome.result)),
  )
}

/// The server refused the prepare of a statement: a `prepare` or the first
/// run of a statement.
pub fn handle_prepare_refusal(
  request: StatementRequest(text),
  report: ServerReport(text),
  status: TransactionStatus,
) -> Nil {
  case request {
    PrepareStatement(reply: reply_to, ..) ->
      reply(reply_to, Error(PrepareRefused(report, status)))
    RunStatement(details) ->
      reply(details.reply, Error(RunRefused(report, status)))
  }
}

pub fn run_failure(
  failure: Failure(text),
  status: TransactionStatus,
) -> RunError(text) {
  case failure {
    ServerError(report) -> RunRefused(report, status)
    CopyNotSupported(_report) -> RunCopyRefused
  }
}

fn handle_prepare_answer(
  state: State(text),
  outcome: query_step.Outcome(
    StatementDescription(text),
    ServerReport(text),
    text,
  ),
  reply_to: ReplyTo(Result(Prepared(text), PrepareError(text))),
) -> State(text) {
  let state = handle_step(state, outcome.asynchronous_messages)
  let tracker = handle_prepare(state.tracker, outcome)
  let warning_code = state.warning_code
  let result =
    outcome.result
    |> result.map(Prepared(_, warning_code:))
    |> map_error(PrepareRefused(_, outcome.status))
  reply(reply_to, result)
  State(..state, tracker:)
}

fn create_result_error(result: Result(value, error)) -> Result(error, Nil) {
  case result {
    Ok(_value) -> Error(Nil)
    Error(error) -> Ok(error)
  }
}

fn handle_run_answer(
  state: State(text),
  outcome: query_step.Outcome(StatementResult(text), Failure(text), text),
  reply_to: ReplyTo(Result(Outcome(text), error)),
  failing: fn(Failure(text), TransactionStatus) -> error,
) -> State(text) {
  let state = handle_step(state, outcome.asynchronous_messages)
  let tracker = apply_step(state.tracker, outcome)
  let #(state, result) = case outcome.result {
    Ok(statement) -> {
      let #(state, single) =
        get_pending(state, plain_outcome(statement, outcome.status))
      #(state, Ok(single))
    }
    Error(failure) -> #(state, Error(failing(failure, outcome.status)))
  }
  reply(reply_to, result)
  State(..state, tracker:)
}

/// A fixed statement is not a COPY, so a COPY answer breaks the
/// protocol.
fn create_fixed_statement_run_failure(
  failure: Failure(text),
  status: TransactionStatus,
) -> FixedStatementError(text) {
  case failure {
    ServerError(report) -> FixedStatementRefused(report, status)
    CopyNotSupported(_report) -> FixedStatementAnswerUnexpected
  }
}
