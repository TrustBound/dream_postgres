//// A caller's side of a request: the connection handle, and the call that sends
//// a request and waits for its answer.

import dream_postgres/internal/driver/connection/outcome.{type Outcome}
import dream_postgres/internal/driver/connection/process_message.{
  type DescriptionSource, type Message, type Prepared, type Request,
  type Snapshot, PrepareStatement, Request, RunDetails, RunStatement,
  SnapshotRequest, StatementRequest,
}
import dream_postgres/internal/driver/connection/reply.{
  type CallFailure, type ReplyTo, CallDeadlinePassed, CallProcessDown,
  call_process,
}
import dream_postgres/internal/driver/connection/request_failure.{
  type ConnectionStateError, type PrepareError, type RequestFailure,
  type RunError, ConnectionProcessDown, DeadlinePassed, NoAnswerInTime,
  ProcessGone,
}
import dream_postgres/internal/driver/deadline.{
  type RequestDeadline, Within, extend,
}
import dream_postgres/internal/driver/message.{type Format}
import dream_postgres/internal/driver/session_text.{type SessionText}
import dream_postgres/internal/driver/trace.{type SpanTarget}
import dream_postgres/raw.{type Cell}
import gleam/erlang/process.{type Pid, type Subject}
import gleam/option.{None}
import gleam/result.{map_error}

/// A connection process.
pub type Connection(text) {
  Connection(
    subject: Subject(Message(text)),
    pid: Pid,
    /// How much longer than its deadline a caller waits for the answer:
    /// the time of a cancel, and of a reconnect that runs before the
    /// request.
    reply_margin_milliseconds: Int,
    /// The database and the server that each span of a statement names.
    span_target: SpanTarget,
    /// How the session reads and writes its texts, and what a span may
    /// record of a statement's SQL.
    session_text: SessionText(text),
  )
}

/// Sends a message and waits for its answer, for the end of the process,
/// or for the time of `wait`.
pub fn call(
  connection: Connection(text),
  make: fn(ReplyTo(reply)) -> Message(text),
  wait: RequestDeadline,
) -> Result(reply, RequestFailure(text)) {
  call_process(connection.pid, send_request(connection, make, _), wait)
  |> map_error(call_failure)
}

pub fn call_failure(failure: CallFailure) -> RequestFailure(text) {
  case failure {
    CallProcessDown -> ConnectionProcessDown
    CallDeadlinePassed -> DeadlinePassed(cancelled: False)
  }
}

pub fn send_request(
  connection: Connection(text),
  make: fn(ReplyTo(reply)) -> Message(text),
  reply_to: ReplyTo(reply),
) -> Nil {
  process.send(connection.subject, make(reply_to))
}

/// Sends a request and waits for its answer: the deadline and the reply
/// margin, or until the answer when the request has no deadline. A call
/// that fails gives its failure to `failed`, which makes the request's own
/// error of it.
pub fn request(
  connection: Connection(text),
  make: fn(ReplyTo(Result(value, error))) -> Request(text),
  deadline: RequestDeadline,
  failed: fn(RequestFailure(text)) -> error,
) -> Result(value, error) {
  let wait = extend(deadline, by: connection.reply_margin_milliseconds)
  call(connection, request_message(make, deadline, _), wait)
  |> map_error(failed)
  |> result.flatten
}

pub fn request_message(
  make: fn(ReplyTo(reply)) -> Request(text),
  deadline: RequestDeadline,
  reply_to: ReplyTo(reply),
) -> Message(text) {
  Request(make(reply_to), deadline)
}

fn state_error(failure: CallFailure) -> ConnectionStateError {
  case failure {
    CallProcessDown -> ProcessGone
    CallDeadlinePassed -> NoAnswerInTime
  }
}

/// Reads the state of the process. Only the process can fail it: it is
/// gone, or it did not answer in time. The process answers at once, unless
/// it connects again, which takes up to the setup timeout: the caller waits
/// the reply margin, which is longer.
pub fn snapshot(
  connection: Connection(text),
) -> Result(Snapshot(text), ConnectionStateError) {
  call_process(
    connection.pid,
    send_request(connection, SnapshotRequest, _),
    Within(connection.reply_margin_milliseconds),
  )
  |> map_error(state_error)
}

pub fn prepare_request(
  sql: text,
  source: DescriptionSource,
  reply_to: ReplyTo(Result(Prepared(text), PrepareError(text))),
) -> Request(text) {
  StatementRequest(PrepareStatement(sql, source, reply_to))
}

pub fn run_request(
  sql: text,
  parameters: List(Cell),
  result_formats: List(Format),
  reply_to: ReplyTo(Result(Outcome(text), RunError(text))),
) -> Request(text) {
  StatementRequest(
    RunStatement(RunDetails(sql, parameters, result_formats, reply_to, None)),
  )
}
