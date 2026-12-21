//// The answers of the server in a COPY flow: CopyInResponse, CopyOutResponse,
//// CopyData, and CopyDone.

import dream_postgres/internal/driver/encode.{
  copy_abandonment, copy_done, copy_refusal, sync,
}
import dream_postgres/internal/driver/message.{
  type BackendMessage, CommandComplete, CopyBothResponse, CopyDataFromServer,
  CopyDoneFromServer, CopyInResponse, CopyOutResponse,
}
import dream_postgres/internal/driver/query/machine.{
  type Machine, type Transition, Continue, CopyBeganSignal, CopyRowSignal,
  ExpectCopy, ExtendedProtocol, Machine, NoCopySignal, SimpleProtocol,
  get_wait_with, get_with_phase, unexpected,
}
import dream_postgres/internal/driver/query/result_rows.{
  handle_command_completion,
}
import dream_postgres/internal/driver/query/step.{
  type Phase, type UnexpectedMessage, AwaitingCopyComplete,
  AwaitingReadyForQuery, AwaitingStatementResult, CopyFrom, CopyTo, CopyingIn,
  ReadingCopyOut,
}
import gleam/result.{map}

/// Takes the COPY of the copy step's direction, and refuses any other. To
/// refuse a `COPY ... FROM STDIN` the step sends CopyFail; for a copy in
/// both directions it sends CopyDone. The server ignores a Sync during a
/// copy, so in the extended protocol a new Sync follows.
pub fn copy_answer(
  machine: Machine(text),
  message: BackendMessage(text),
) -> Result(Transition(text), UnexpectedMessage(text)) {
  case message {
    CopyInResponse(..) -> Ok(copy_in_started(machine))
    CopyOutResponse(..) -> Ok(copy_out_started(machine))
    CopyBothResponse(..) ->
      Ok(handle_copy_refusal(machine, copy_done(), ReadingCopyOut))
    _ -> unexpected(machine, message)
  }
}

pub fn copy_out_answer(
  machine: Machine(text),
  message: BackendMessage(text),
) -> Result(Transition(text), UnexpectedMessage(text)) {
  case message {
    CopyDataFromServer(data:) ->
      Ok(get_wait_with(get_copied_row(machine, data)))
    CopyDoneFromServer ->
      Ok(get_wait_with(Machine(..machine, phase: AwaitingCopyComplete)))
    _ -> unexpected(machine, message)
  }
}

/// The CommandComplete that ends a COPY, with the row count of its tag.
pub fn copy_end_answer(
  machine: Machine(text),
  message: BackendMessage(text),
) -> Result(Transition(text), UnexpectedMessage(text)) {
  let phase = case machine.protocol {
    ExtendedProtocol -> AwaitingReadyForQuery
    SimpleProtocol -> AwaitingStatementResult
  }
  handle_end_message(message, machine, phase)
}

/// The copy step's `COPY ... FROM STDIN` reads data now, unless the app
/// abandoned it before it started: then it gets CopyFail and Sync at once.
fn copy_in_started(machine: Machine(text)) -> Transition(text) {
  let began = Machine(..machine, phase: CopyingIn, copy_began: True)
  handle_copy_in(machine, began)
}

/// The rows of the copy step's `COPY ... TO STDOUT` follow now. The step
/// tells the start only when the app did not abandon the COPY before.
fn copy_out_started(machine: Machine(text)) -> Transition(text) {
  let signal = case machine.copy_abandoned {
    True -> NoCopySignal
    False -> CopyBeganSignal
  }
  handle_copy_out(machine, signal)
}

fn handle_copy_refusal(
  machine: Machine(text),
  answer: BitArray,
  phase: Phase,
) -> Transition(text) {
  let send = case machine.protocol {
    ExtendedProtocol -> <<answer:bits, sync():bits>>
    SimpleProtocol -> answer
  }
  Continue(send:, machine: Machine(..machine, phase:, copy_refused: True))
}

/// The server sends a `COPY ... TO STDOUT` to its end without an answer,
/// so the step only reads it.
fn handle_copy_out_refusal(machine: Machine(text)) -> Transition(text) {
  get_wait_with(Machine(..machine, phase: ReadingCopyOut, copy_refused: True))
}

/// A row of the copy step's own `COPY ... TO STDOUT` goes to the app,
/// unless the app abandoned the COPY. The rows of a refused COPY are
/// dropped.
fn get_copied_row(machine: Machine(text), row: BitArray) -> Machine(text) {
  case is_copy_active(machine) {
    True -> Machine(..machine, copy_signal: CopyRowSignal(row))
    False -> machine
  }
}

fn handle_end_message(
  message: BackendMessage(text),
  machine: Machine(text),
  phase: Phase,
) {
  case message {
    CommandComplete(tag:) ->
      handle_command_completion(machine, tag)
      |> map(get_with_phase(_, phase))
      |> map(get_wait_with)
    _ -> unexpected(machine, message)
  }
}

fn handle_copy_in(machine: Machine(text), began: Machine(text)) {
  case machine.copy_mode, machine.copy_abandoned {
    ExpectCopy(CopyFrom), False ->
      get_wait_with(Machine(..began, copy_signal: CopyBeganSignal))
    ExpectCopy(CopyFrom), True ->
      Continue(
        send: <<copy_abandonment():bits, sync():bits>>,
        machine: Machine(..began, copy_in_ended: True),
      )
    _, _ -> handle_copy_refusal(machine, copy_refusal(), AwaitingCopyComplete)
  }
}

fn handle_copy_out(machine: Machine(text), signal: machine.CopySignal) {
  case machine.copy_mode {
    ExpectCopy(CopyTo) ->
      Machine(
        ..machine,
        phase: ReadingCopyOut,
        copy_began: True,
        copy_signal: signal,
      )
      |> get_wait_with
    _ -> handle_copy_out_refusal(machine)
  }
}

fn is_copy_active(machine: Machine(text)) -> Bool {
  machine.copy_began && !machine.copy_abandoned
}
