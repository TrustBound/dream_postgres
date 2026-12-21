//// A request that the process does not run: why, and what the caller gets.

import dream_postgres/internal/driver/connection/copy_exchange.{
  CopyFaultFailed, StartRefused,
}
import dream_postgres/internal/driver/connection/copy_process.{
  get_answer_session,
}
import dream_postgres/internal/driver/connection/deadline_timer.{stop_timer}
import dream_postgres/internal/driver/connection/outcome.{type Outcome}
import dream_postgres/internal/driver/connection/process_message.{
  type Request, type StatementRequest, CopyRequest, FixedStatementRunRequest,
  FixedStatementSimpleQueryRequest, PrepareStatement, RunStatement,
  SettledStatusRequest, SimpleQueryRequest, StatementRequest,
}
import dream_postgres/internal/driver/connection/reply.{type ReplyTo, reply}
import dream_postgres/internal/driver/connection/request_failure.{
  type FixedStatementError, type PrepareError, type Refusal, type RequestFailure,
  type RunError, type SettleError, type SimpleQueryError, FixedStatementFailed,
  FixedStatementNotConnected, PrepareFailed, PrepareNotConnected,
  PrepareUnencodable, RefusedNotConnected, RefusedWithFailure, RunFailed,
  RunNotConnected, RunUnencodable, SettleFailed, SettleNotConnected,
  SimpleQueryNotConnected, SimpleQueryRequestFailed, SimpleQueryUnencodable,
}
import dream_postgres/internal/driver/connection/state.{
  type Running, type Ticket, RunningCachedRun, RunningCopy,
  RunningFixedStatementRun, RunningFixedStatementSimpleQuery,
  RunningNamedPrepare, RunningPrepare, RunningRun, RunningSimpleQuery,
}
import dream_postgres/internal/driver/encode.{encode}
import dream_postgres/internal/driver/message.{
  type EncodeError, type FrontendMessage,
}
import dream_postgres/internal/driver/session_text.{type SessionText}
import gleam/bit_array.{concat}
import gleam/list.{try_map}
import gleam/option.{None}
import gleam/result.{map}

pub fn handle_ticket_refusal(
  ticket: Ticket(text),
  refusal: Refusal(text),
) -> Nil {
  stop_timer(ticket.timer)
  refuse(ticket.request, refusal)
}

/// Fails the request that runs: the connection broke, or its deadline
/// passed.
pub fn handle_running_refusal(
  running: Running(text),
  failure: RequestFailure(text),
) -> Nil {
  case running {
    RunningPrepare(reply: reply_to, ..) ->
      reply(reply_to, Error(PrepareFailed(failure)))
    RunningRun(reply: reply_to, ..) ->
      reply(reply_to, Error(RunFailed(failure)))
    RunningSimpleQuery(reply: reply_to, ..) ->
      reply(reply_to, Error(SimpleQueryRequestFailed(failure)))
    RunningFixedStatementRun(reply: reply_to, ..) ->
      reply(reply_to, Error(FixedStatementFailed(failure)))
    RunningFixedStatementSimpleQuery(reply: reply_to, ..) ->
      reply(reply_to, Error(FixedStatementFailed(failure)))
    RunningNamedPrepare(request:, ..) ->
      handle_statement_refusal(request, RefusedWithFailure(failure))
    RunningCachedRun(details:, ..) ->
      reply(details.reply, Error(RunFailed(failure)))
    RunningCopy(session:, ..) ->
      get_answer_session(session, Error(CopyFaultFailed(failure)), None)
  }
}

pub fn handle_query_encoding_error(
  reply_to: ReplyTo(Result(List(Outcome(text)), SimpleQueryError(text))),
  error: EncodeError,
) -> Nil {
  reply(reply_to, Error(SimpleQueryUnencodable(error)))
}

pub fn handle_statement_encoding_error(
  statement: StatementRequest(text),
  error: EncodeError,
) -> Nil {
  case statement {
    PrepareStatement(reply: reply_to, ..) ->
      reply(reply_to, Error(PrepareUnencodable(error)))
    RunStatement(details) -> reply(details.reply, Error(RunUnencodable(error)))
  }
}

pub fn serialize_all(
  messages: List(FrontendMessage(text)),
  session_text: SessionText(text),
) -> Result(BitArray, EncodeError) {
  try_map(messages, encode(_, session_text)) |> map(concat)
}

pub fn statement_sql(statement: StatementRequest(text)) -> text {
  case statement {
    PrepareStatement(sql:, ..) -> sql
    RunStatement(details) -> details.sql
  }
}

/// Refuses a request that the process does not run, with the request's
/// own error.
fn refuse(request: Request(text), refusal: Refusal(text)) -> Nil {
  case request {
    StatementRequest(statement) -> handle_statement_refusal(statement, refusal)
    SettledStatusRequest(reply: reply_to) ->
      reply(reply_to, Error(handle_refusal(refusal)))
    SimpleQueryRequest(reply: reply_to, ..) ->
      reply(reply_to, Error(create_simple_query_refusal(refusal)))
    FixedStatementRunRequest(reply: reply_to, ..) ->
      reply(reply_to, Error(create_fixed_statement_refusal(refusal)))
    FixedStatementSimpleQueryRequest(reply: reply_to, ..) ->
      reply(reply_to, Error(create_fixed_statement_refusal(refusal)))
    CopyRequest(reply: reply_to, ..) ->
      reply(reply_to, Error(StartRefused(refusal)))
  }
}

fn handle_statement_refusal(
  statement: StatementRequest(text),
  refusal: Refusal(text),
) -> Nil {
  case statement {
    PrepareStatement(reply: reply_to, ..) ->
      reply(reply_to, Error(create_prepare_refusal(refusal)))
    RunStatement(details) -> reply(details.reply, Error(run_refusal(refusal)))
  }
}

fn handle_refusal(refusal: Refusal(text)) -> SettleError(text) {
  case refusal {
    RefusedWithFailure(failure) -> SettleFailed(failure)
    RefusedNotConnected(error) -> SettleNotConnected(error)
  }
}

fn create_simple_query_refusal(
  refusal: Refusal(text),
) -> SimpleQueryError(text) {
  case refusal {
    RefusedWithFailure(failure) -> SimpleQueryRequestFailed(failure)
    RefusedNotConnected(error) -> SimpleQueryNotConnected(error)
  }
}

fn create_fixed_statement_refusal(
  refusal: Refusal(text),
) -> FixedStatementError(text) {
  case refusal {
    RefusedWithFailure(failure) -> FixedStatementFailed(failure)
    RefusedNotConnected(error) -> FixedStatementNotConnected(error)
  }
}

fn create_prepare_refusal(refusal: Refusal(text)) -> PrepareError(text) {
  case refusal {
    RefusedWithFailure(failure) -> PrepareFailed(failure)
    RefusedNotConnected(error) -> PrepareNotConnected(error)
  }
}

fn run_refusal(refusal: Refusal(text)) -> RunError(text) {
  case refusal {
    RefusedWithFailure(failure) -> RunFailed(failure)
    RefusedNotConnected(error) -> RunNotConnected(error)
  }
}
