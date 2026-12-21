//// Inputs of the copy step of `dream_postgres/internal/driver/query/copy_step` for its
//// tests: messages of the server and calls of the app, in the flows of the
//// PostgreSQL documentation ("Message Flow", "COPY Operations"), and what
//// the step gives back for each.

import dream_postgres/internal/driver/message.{
  type BackendEvent, type ServerReport, type TransactionStatus, BindComplete,
  CopyInResponse, CopyOutResponse, ParseComplete, Reply, ServerReport,
  TextFormat,
}
import dream_postgres/internal/driver/query/copy_step.{
  type CopyState, type CopyStep, CopyStarted, CopyWait, handle_copy_step,
  start_copy,
}
import dream_postgres/internal/driver/query/step.{
  type CopyResult, type Failure, type Outcome, type Phase,
  type UnexpectedMessage, CopyFrom, Outcome,
}
import gleam/bit_array.{concat}
import gleam/list.{append, fold, repeat}
import gleam/option.{None}

/// What happens next: a message of the server, or a call of the app.
pub type Input {
  FromServer(message: BackendEvent(String))
  AppFinishes
  AppAbandons
  DeadlinePasses
}

/// What the step gave for one input, without its state.
pub type Seen {
  Started
  Row(row: BitArray)
  Sent(bytes: BitArray)
  Waited
  Finished(outcome: Outcome(CopyResult, Failure(String), String))
  ConnectionEnded(report: ServerReport(String))
  Unexpected(phase: Phase)
}

/// A server report with only a severity, a code and a message.
pub fn report(
  severity: String,
  code: String,
  text: String,
) -> ServerReport(String) {
  ServerReport(
    severity:,
    localized_severity: severity,
    code:,
    message: text,
    detail: None,
    hint: None,
    position: None,
    internal_position: None,
    internal_query: None,
    context: None,
    schema: None,
    table: None,
    column: None,
    data_type: None,
    constraint: None,
    file: None,
    line: None,
    routine: None,
    other_fields: [],
  )
}

/// The server's error for a row that is not valid.
pub fn invalid_row() -> ServerReport(String) {
  report("ERROR", "22P02", "invalid input syntax for type integer: \"x\"")
}

/// The server's error for a COPY that the client abandoned.
pub fn abandoned_report() -> ServerReport(String) {
  report(
    "ERROR",
    "57014",
    "COPY from stdin failed: the client abandoned the COPY",
  )
}

/// The start of a `COPY ... FROM STDIN`, up to its CopyInResponse.
pub fn copy_in_start() -> List(Input) {
  [
    FromServer(Reply(ParseComplete)),
    FromServer(Reply(BindComplete)),
    FromServer(Reply(CopyInResponse(TextFormat, [TextFormat]))),
  ]
}

/// The start of a `COPY ... TO STDOUT`, up to its CopyOutResponse.
pub fn copy_out_start() -> List(Input) {
  [
    FromServer(Reply(ParseComplete)),
    FromServer(Reply(BindComplete)),
    FromServer(Reply(CopyOutResponse(TextFormat, [TextFormat]))),
  ]
}

/// The start of a `COPY ... FROM STDIN`, followed by `inputs`.
pub fn after_copy_in_start(inputs: List(Input)) -> List(Input) {
  append(copy_in_start(), inputs)
}

/// The start of a `COPY ... TO STDOUT`, followed by `inputs`.
pub fn after_copy_out_start(inputs: List(Input)) -> List(Input) {
  append(copy_out_start(), inputs)
}

/// The bytes of a Sync.
pub fn sync() -> BitArray {
  <<"S", 4:32>>
}

/// The bytes of a CopyDone and a Sync.
pub fn copy_done_and_sync() -> BitArray {
  <<"c", 4:32, "S", 4:32>>
}

/// The bytes of the CopyFail that abandons a COPY, and a Sync.
pub fn copy_fail_and_sync() -> BitArray {
  <<"f", 34:32, "the client abandoned the COPY":utf8, 0, "S", 4:32>>
}

/// The bytes of the CopyFail that refuses a COPY, and a Sync.
pub fn copy_refusal_and_sync() -> BitArray {
  <<"f", 39:32, "COPY is not supported by this step":utf8, 0, "S", 4:32>>
}

/// What the step gives for its ReadyForQuery, with no asynchronous
/// message.
pub fn finished(
  result: Result(CopyResult, Failure(String)),
  status: TransactionStatus,
) -> Seen {
  Finished(Outcome(result:, status:, asynchronous_messages: []))
}

/// `count` bytes of the letter a.
pub fn repeated_byte(count: Int) -> BitArray {
  repeat(<<"a":utf8>>, count) |> concat
}

/// A copy step for `COPY ... FROM STDIN` after its CopyInResponse.
pub fn started_copy_in() -> CopyState(String) {
  let start = start_copy("COPY t FROM STDIN", CopyFrom)
  fold(copy_in_start(), start.state, take_message)
}

fn take_message(state: CopyState(String), input: Input) -> CopyState(String) {
  case input {
    FromServer(message) ->
      stepped_state(handle_copy_step(state, message), state)
    _app_call -> state
  }
}

fn stepped_state(
  step: Result(CopyStep(String), UnexpectedMessage(String)),
  before: CopyState(String),
) -> CopyState(String) {
  case step {
    Ok(CopyStarted(state)) -> state
    Ok(CopyWait(state)) -> state
    _other -> before
  }
}
