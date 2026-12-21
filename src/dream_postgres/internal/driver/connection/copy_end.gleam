//// The end of a COPY: the caller finishes it, abandons it, or ends.

import dream_postgres/internal/driver/connection/copy_data.{parse_on, parse_row}
import dream_postgres/internal/driver/connection/copy_exchange.{
  type CopyNotice, type CopySession, type EndedCopy, AbandonCopy, CallerLeft,
  CompleteCopy, CopySession, Finish, RowTaken,
}
import dream_postgres/internal/driver/connection/copy_process.{get_running_copy}
import dream_postgres/internal/driver/connection/running_request.{
  run_next_request, sent,
}
import dream_postgres/internal/driver/connection/state.{
  type State, Open, RunningCopy, State,
}
import dream_postgres/internal/driver/query/copy_step.{
  type CopyState, handle_copy_completion, stop_copy_exchange,
}
import dream_postgres/internal/driver/transport.{type Connection, send}
import gleam/erlang/process.{type Down, demonitor_process}
import gleam/erlang/reference.{type Reference}
import gleam/option.{None, Some}

/// A notice of the caller of the COPY `id`.
pub fn copy_notice(
  state: State(text),
  id: Reference,
  notice: CopyNotice,
) -> State(text) {
  case notice {
    RowTaken -> parse_row(state, id)
    Finish(ending: CompleteCopy) ->
      stop_copy_side(state, id, handle_copy_completion)
    Finish(ending: AbandonCopy) | CallerLeft ->
      stop_copy_side(state, id, stop_copy_exchange)
  }
}

/// Ends the COPY that runs, if one runs, with the bytes that `ending`
/// gives.
pub fn stop_running_copy(
  state: State(text),
  ending: fn(CopyState(text)) -> #(CopyState(text), BitArray),
) -> State(text) {
  case state.running, state.link {
    Some(RunningCopy(state: copy_state, session:)), Open(socket:, ..) ->
      stop_copy(state, ending(copy_state), session, socket)
    _, _ -> state
  }
}

/// The caller of a COPY ended: the COPY is abandoned, or its end is
/// dropped.
pub fn handle_caller_down(state: State(text), down: Down) -> State(text) {
  case state.running, state.copy, state.link {
    Some(RunningCopy(state: copy_state, session:)), _, Open(socket:, ..)
      if session.monitor == down.monitor
    ->
      CopySession(..session, finished: True)
      |> stop_copy(state, stop_copy_exchange(copy_state), _, socket)
    _, Some(ended), _ if ended.monitor == down.monitor ->
      remove_ended_copy(state, ended)
    _, _, _ -> state
  }
}

/// The caller ends its side of the COPY `id`. A COPY that runs ends with
/// the bytes that `ending` gives, and its end goes to the caller when the
/// server ended it. The end of a COPY that ended already is dropped, and
/// the process serves the next request. A COPY that is over changes
/// nothing.
fn stop_copy_side(
  state: State(text),
  id: Reference,
  ending: fn(CopyState(text)) -> #(CopyState(text), BitArray),
) -> State(text) {
  case state.running, state.copy, state.link {
    Some(RunningCopy(state: copy_state, session:)), _, Open(socket:, ..)
      if session.id == id
    ->
      CopySession(..session, finished: True)
      |> stop_copy(state, ending(copy_state), _, socket)
    _, Some(ended), _ if ended.id == id -> remove_ended_copy(state, ended)
    _, _, _ -> state
  }
}

/// The caller of an ended COPY needs it no more: the process watches the
/// caller no more, and serves the next request.
fn remove_ended_copy(
  state: State(text),
  ended: EndedCopy(text),
) -> State(text) {
  demonitor_process(ended.monitor)
  run_next_request(State(..state, copy: None))
}

/// Sends the bytes that end the COPY, stops waiting for the caller to take
/// a row, and reads on to the end of the COPY. The step drops the rows
/// after it.
fn stop_copy(
  state: State(text),
  stopped: #(CopyState(text), BitArray),
  session: CopySession(text),
  socket: Connection,
) -> State(text) {
  let #(copy_state, bytes) = stopped
  get_running_copy(state, copy_state, CopySession(..session, row_pushed: False))
  |> sent(send(bytes, socket), socket)
  |> parse_on
}
