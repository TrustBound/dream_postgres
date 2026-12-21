//// The answer of the process to a caller when a Simple Query ends.

import dream_postgres/internal/driver/connection/notices.{
  get_outcomes, handle_step,
}
import dream_postgres/internal/driver/connection/outcome.{type Outcome}
import dream_postgres/internal/driver/connection/reply.{type ReplyTo, reply}
import dream_postgres/internal/driver/connection/request_failure.{
  type FixedStatementError, type SimpleQueryError,
  FixedStatementAnswerUnexpected, FixedStatementRefused, SimpleQueryCopyRefused,
  SimpleQueryFailed, SimpleQueryRefused,
}
import dream_postgres/internal/driver/connection/state.{
  type Finisher, type State, State,
}
import dream_postgres/internal/driver/message.{type TransactionStatus}
import dream_postgres/internal/driver/query/step.{
  type Failure, type SimpleQueryFailure, type StatementResult, CopyNotSupported,
  ServerError, SimpleQueryFailure,
} as query_step
import dream_postgres/internal/driver/transaction.{apply_simple_query}

pub fn simple_query_finisher(
  reply_to: ReplyTo(Result(List(Outcome(text)), SimpleQueryError(text))),
) -> Finisher(
  query_step.Outcome(
    List(StatementResult(text)),
    SimpleQueryFailure(text),
    text,
  ),
  text,
) {
  fn(state, _socket, outcome) {
    handle_simple_query_result(
      state,
      outcome,
      reply_to,
      create_simple_query_failure,
    )
  }
}

pub fn fixed_statement_simple_query_finisher(
  reply_to: ReplyTo(Result(List(Outcome(text)), FixedStatementError(text))),
) -> Finisher(
  query_step.Outcome(
    List(StatementResult(text)),
    SimpleQueryFailure(text),
    text,
  ),
  text,
) {
  fn(state, _socket, outcome) {
    handle_simple_query_result(
      state,
      outcome,
      reply_to,
      create_fixed_statement_simple_query_failure,
    )
  }
}

fn handle_simple_query_result(
  state: State(text),
  outcome: query_step.Outcome(
    List(StatementResult(text)),
    SimpleQueryFailure(text),
    text,
  ),
  reply_to: ReplyTo(Result(List(Outcome(text)), error)),
  failing: fn(Failure(text), TransactionStatus, List(Outcome(text))) -> error,
) -> State(text) {
  let state = handle_step(state, outcome.asynchronous_messages)
  let tracker = apply_simple_query(state.tracker, outcome)
  let #(state, result) = create_simple_query_result(state, outcome, failing)
  reply(reply_to, result)
  State(..state, tracker:)
}

fn create_simple_query_result(
  state: State(text),
  outcome: query_step.Outcome(
    List(StatementResult(text)),
    SimpleQueryFailure(text),
    text,
  ),
  failing: fn(Failure(text), TransactionStatus, List(Outcome(text))) -> error,
) -> #(State(text), Result(List(Outcome(text)), error)) {
  case outcome.result {
    Ok(statements) -> {
      let #(state, outcomes) = get_outcomes(state, statements, outcome.status)
      #(state, Ok(outcomes))
    }
    Error(SimpleQueryFailure(completed:, failure:)) -> {
      let #(state, outcomes) = get_outcomes(state, completed, outcome.status)
      #(state, Error(failing(failure, outcome.status, outcomes)))
    }
  }
}

/// A fixed statement is one statement that is not a COPY, so an
/// error after a result and a COPY answer break the protocol.
fn create_fixed_statement_simple_query_failure(
  failure: Failure(text),
  status: TransactionStatus,
  completed: List(Outcome(text)),
) -> FixedStatementError(text) {
  case failure, completed {
    ServerError(report), [] -> FixedStatementRefused(report, status)
    ServerError(_report), [_ran, ..] | CopyNotSupported(_report), _ran ->
      FixedStatementAnswerUnexpected
  }
}

/// The first statement of a simple query that fails is refused; a later one
/// fails the simple query after the ones that ran.
fn create_simple_query_failure(
  failure: Failure(text),
  status: TransactionStatus,
  completed: List(Outcome(text)),
) -> SimpleQueryError(text) {
  case failure, completed {
    ServerError(report), [] -> SimpleQueryRefused(report, status)
    ServerError(report), _ran -> SimpleQueryFailed(completed, report, status)
    CopyNotSupported(_report), _ran -> SimpleQueryCopyRefused(completed)
  }
}
