//// A COPY in the process: the rows that it pushes to the caller and the end
//// that it settles.

import dream_postgres/internal/driver/connection/copy_exchange.{
  type CopyFault, type CopySession, type EndedCopy, CopyFaultFailed,
  CopyFaultNotStarted, CopyFaultRefused, CopySession, EndedCopy, PushedEnd,
  PushedRow, StartEnded,
}
import dream_postgres/internal/driver/connection/notices.{get_pending}
import dream_postgres/internal/driver/connection/outcome.{Outcome}
import dream_postgres/internal/driver/connection/reply.{type ReplyTo, reply}
import dream_postgres/internal/driver/connection/request_failure.{
  type ChunkError, type RequestFailure, ChunkCopyNotRunning, ChunkFailed,
  ChunkRefused, DeadlinePassed,
}
import dream_postgres/internal/driver/connection/state.{
  type State, Current, RunningCopy, State,
}
import dream_postgres/internal/driver/query/copy_step.{type CopyState}
import dream_postgres/internal/driver/query/step.{
  type CopyResult, type Failure, CopyCompleted, CopyNotSupported, NoCopyStarted,
  ServerError,
} as query_step
import gleam/erlang/process.{demonitor_process}
import gleam/list.{each}
import gleam/option.{type Option, None, Some}
import gleam/result.{map_error}

pub fn get_running_copy(
  state: State(text),
  copy_state: CopyState(text),
  session: CopySession(text),
) -> State(text) {
  State(..state, running: Some(RunningCopy(copy_state, session)))
}

/// A row goes to the caller. The process reads nothing more from the
/// socket until the caller took it.
pub fn copy_row(
  state: State(text),
  copy_state: CopyState(text),
  session: CopySession(text),
  row: BitArray,
) -> State(text) {
  reply(session.pushes, PushedRow(row))
  get_running_copy(state, copy_state, CopySession(..session, row_pushed: True))
}

/// The row count of the COPY, or why there is none. A statement that ran
/// in place of the COPY gives its outcome, with the pending notices and
/// notifications.
pub fn copy_result(
  state: State(text),
  outcome: query_step.Outcome(CopyResult, Failure(text), text),
) -> #(State(text), Result(Int, CopyFault(text))) {
  case outcome.result {
    Ok(CopyCompleted(count:)) -> #(state, Ok(count))
    Ok(NoCopyStarted(result:)) -> handle_completed_copy(state, result, outcome)
    Error(CopyNotSupported(..)) -> #(state, Error(CopyFaultNotStarted(None)))
    Error(ServerError(report)) -> #(
      state,
      Error(CopyFaultRefused(report, outcome.status)),
    )
  }
}

pub fn create_deadline_result(
  state: State(text),
  ended: Result(Int, CopyFault(text)),
) -> Result(Int, CopyFault(text)) {
  case state.current {
    Some(Current(deadline_passed: True, cancel_confirmed:, ..)) ->
      Error(CopyFaultFailed(DeadlinePassed(cancelled: cancel_confirmed)))
    _ -> ended
  }
}

/// Gives the end of the COPY to its caller, and keeps the end while the
/// caller did not finish its side yet.
pub fn handle_copy(
  session: CopySession(text),
  ended: Result(Int, CopyFault(text)),
  warning_code: Option(String),
) -> Option(EndedCopy(text)) {
  get_answer_session(session, ended, warning_code)
  stop_session(session, ended)
}

/// Gives the end of the COPY to each chunk that waits for it, and to the
/// caller: to its start, when it still waits for the start, else as a
/// push.
pub fn get_answer_session(
  session: CopySession(text),
  ended: Result(Int, CopyFault(text)),
  warning_code: Option(String),
) -> Nil {
  each(session.waiting_chunks, reply(_, create_chunk_answer(ended)))
  case session.start {
    Some(start) ->
      reply(start, result.replace(ended, Nil) |> map_error(StartEnded))
    None -> reply(session.pushes, PushedEnd(ended, warning_code))
  }
}

/// A chunk that met the end of its COPY: the failure or the refusal that
/// ended it. A COPY that ended with no failure takes no more data.
pub fn create_chunk_answer(
  ended: Result(Int, CopyFault(text)),
) -> Result(Nil, ChunkError(text)) {
  case ended {
    Error(CopyFaultFailed(failure)) -> Error(ChunkFailed(failure))
    Error(CopyFaultRefused(report, status)) ->
      Error(ChunkRefused(report, status))
    Ok(_count) | Error(CopyFaultNotStarted(..)) -> Error(ChunkCopyNotRunning)
  }
}

/// A chunk for a COPY that does not run, and that did not end with a
/// failure that the process keeps: it gets `ChunkCopyNotRunning`.
pub fn handle_chunk_refusal(
  reply_to: ReplyTo(Result(Nil, ChunkError(text))),
) -> Nil {
  reply(reply_to, Error(ChunkCopyNotRunning))
}

/// The process pushed a row that the caller did not take yet, so it reads
/// nothing more from the socket.
pub fn paused(state: State(text)) -> Bool {
  case state.running {
    Some(RunningCopy(session: CopySession(row_pushed: True, ..), ..)) -> True
    _ -> False
  }
}

/// A COPY that runs when the connection is lost ends with the loss. One
/// that ended before keeps its own result.
pub fn handle_copy_loss(
  state: State(text),
  failure: RequestFailure(text),
) -> Option(EndedCopy(text)) {
  case state.running {
    Some(RunningCopy(session:, ..)) ->
      stop_session(session, Error(CopyFaultFailed(failure)))
    _ -> state.copy
  }
}

/// A caller that got the end with its start, or that finished its side
/// already, needs the COPY no more, and the process watches it no more.
/// Else the end waits until the caller finishes its side.
fn stop_session(
  session: CopySession(text),
  ended: Result(Int, CopyFault(text)),
) -> Option(EndedCopy(text)) {
  case session.start, session.finished {
    None, False -> Some(EndedCopy(session.id, session.monitor, ended))
    Some(_start), _ | None, True -> {
      demonitor_process(session.monitor)
      None
    }
  }
}

fn handle_completed_copy(
  state: State(text),
  result,
  outcome: query_step.Outcome(CopyResult, Failure(text), text),
) {
  let #(state, completed) =
    get_pending(state, Outcome([], result, [], [], outcome.status))
  #(state, Error(CopyFaultNotStarted(Some(completed))))
}
