//// The caller's side of a COPY: it sends or reads the rows while the connection
//// process keeps the socket.

import dream_postgres/internal/driver/connection/call.{
  type Connection, call, handle_call_error, request_message,
}
import dream_postgres/internal/driver/connection/copy_exchange.{
  type CopyDone, type CopyEnding, type CopyFault, type CopyNotice, type CopyPush,
  type CopyStartError, AbandonCopy, CallerLeft, CompleteCopy, CopyDone,
  CopyFaultFailed, CopyFaultNotStarted, CopyFaultRefused, Finish, PushedEnd,
  PushedRow, RowTaken, StartEnded, StartRefused, StartUnencodable, handle_end,
  handle_push, start_pushes, stop_pushes,
}
import dream_postgres/internal/driver/connection/process_message.{
  CopyNotice, CopyRequest, SendChunk,
}
import dream_postgres/internal/driver/connection/reply.{type ReplyTo}
import dream_postgres/internal/driver/connection/request_failure.{
  type ChunkError, type CopyError, type RequestFailure, AppFailed, ChunkFailed,
  CopyFailed, CopyNotConnected, CopyNotStarted, CopyRefused, CopyUnencodable,
  RefusedNotConnected, RefusedWithFailure,
}
import dream_postgres/internal/driver/connection/statement.{
  type Statement, set_recorded_text,
}
import dream_postgres/internal/driver/connection/tracing.{copy_ending, traced}
import dream_postgres/internal/driver/deadline.{type RequestDeadline, extend}
import dream_postgres/internal/driver/query/step.{
  type CopyDirection, CopyFrom, CopyTo,
}
import gleam/erlang/process.{self, send}
import gleam/erlang/reference.{type Reference, new}
import gleam/result.{map_error, try}

/// What the function of `copy_from` sends its chunks with, while its COPY
/// runs.
pub opaque type CopySender(text) {
  CopySender(
    connection: Connection(text),
    /// The COPY of this sender. The caller makes it, so it can end the
    /// COPY even before the connection process answered the start.
    id: Reference,
    /// How long the caller waits for each answer or push: the deadline of
    /// the COPY and the reply margin, or until it comes when the COPY has
    /// no deadline.
    wait: RequestDeadline,
    /// Where the connection process pushes the rows and the end of the
    /// COPY: a monitor of the connection process that is also an alias of
    /// the caller. Only the process that made the sender waits on it.
    pushes: ReplyTo(CopyPush(text)),
  )
}

/// Streams rows from the app into a table with a `COPY ... FROM STDIN`.
/// `produce` runs in the caller's process and sends the data with
/// `send_chunk`, which returns only when the chunk went to the socket, so
/// the app never makes data faster than the socket takes it. The driver
/// ends the COPY: with CopyDone when `produce` gives `Ok`, and with
/// CopyFail when it gives `Error`, so the server stores no row. The
/// connection serves no other request until `copy_from` returns.
///
/// ## Parameters
///
/// - `connection`: the connection
/// - `sql`: one `COPY ... FROM STDIN` statement, with the format of the
///   data (text, csv or binary)
/// - `deadline`: the longest time for the whole COPY, from
///   the moment the connection process takes the request, with the time
///   of `produce`; `Unbounded` for none. When it passes, the driver ends the COPY on the server,
///   and each `send_chunk` after it gives `ChunkFailed(DeadlinePassed)`. The driver
///   cannot stop `produce` itself, which runs in the caller's process:
///   `copy_from` returns when `produce` returns.
/// - `produce`: makes the data and sends it in chunks
///
/// ## Returns
///
/// - `Ok(count)`: the number of rows that the server stored
/// - `Error(AppFailed(reason))`: `produce` failed; no row is stored
/// - `Error(CopyNotStarted(completed))`: the SQL was not a
///   `COPY ... FROM STDIN`; `completed` holds what ran instead
/// - `Error(CopyRefused(report, status))`: the server refused the COPY or
///   a row
/// - `Error(CopyUnencodable(error))`: the SQL cannot be written
/// - `Error(CopyNotConnected(error))`: a supervised process has not
///   connected yet
/// - `Error(CopyFailed(failure))`: the deadline passed, or the request
///   failed on its connection
pub fn copy_from(
  statement: Statement(text),
  deadline: RequestDeadline,
  connection: Connection(text),
  run produce: fn(CopySender(text)) -> Result(Nil, reason),
) -> Result(Int, CopyError(reason, text)) {
  {
    use <-
      traced(
        statement,
        set_recorded_text(statement, connection.session_text),
        _,
        connection,
        run: copy_ending,
      )
    use sender <- run_with_sender(deadline, connection)
    use Nil <- try(start_copy(sender, CopyFrom, statement.sql, deadline))
    case produce(sender) {
      Ok(Nil) -> stop_copy_session(sender, CompleteCopy)
      Error(reason) ->
        stop_copy_session(sender, AbandonCopy) |> abandoned(reason)
    }
  }
  |> result.map(get_copy_from_value)
}

/// Sends one chunk of the data of a `copy_from`, and returns when the
/// chunk went to the socket. A chunk is any part of the COPY data stream:
/// its end need not be the end of a row.
///
/// ## Parameters
///
/// - `sender`: the sender that `copy_from` gave
/// - `chunk`: the bytes, in the format of the COPY
///
/// ## Returns
///
/// - `Ok(Nil)`: the chunk went to the socket
/// - `Error(ChunkRefused(report, status))`: the server refused the COPY,
///   for example a row that is not valid
/// - `Error(ChunkCopyNotRunning)`: the COPY ended, for example because
///   its `copy_from` returned already
/// - `Error(ChunkFailed(failure))`: the deadline of the COPY passed, or the
///   request failed on its connection
///
/// After an error the server takes no more data: give `Error` from
/// `produce`.
pub fn run_chunk_write(
  sender: CopySender(text),
  chunk: BitArray,
) -> Result(Nil, ChunkError(text)) {
  call(SendChunk(sender.id, chunk, _), sender.wait, sender.connection)
  |> map_error(ChunkFailed)
  |> result.flatten
}

/// Streams rows out of a table with a `COPY ... TO STDOUT`, and folds over
/// them one at a time in the caller's process. The connection process
/// reads the next row from the socket only after `fold` took the last one,
/// so neither process holds the whole result. When `fold` fails, the
/// driver reads the rest of the COPY and drops it, so the session and a
/// transaction that it is in stay usable. The time that this takes grows
/// with the rows that are left, and the deadline bounds it. The
/// connection serves no other request until `copy_to` returns.
///
/// ## Parameters
///
/// - `connection`: the connection
/// - `sql`: one `COPY ... TO STDOUT` statement, with the format of the
///   rows (text, csv or binary)
/// - `deadline`: the longest time for the whole COPY, from
///   the moment the connection process takes the request, with the time
///   of `fold` and of reading the rest after `fold` failed; `Unbounded`
///   for none. When it passes, the driver cancels the COPY on the server, and the next row
///   gives `CopyFailed(DeadlinePassed)`. The driver cannot stop `fold` itself, which
///   runs in the caller's process.
/// - `initial`: the first value of the fold
/// - `fold`: takes the value and the bytes of one row, in the format of
///   the COPY, and gives the next value
///
/// ## Returns
///
/// - `Ok(value)`: the value after the last row
/// - `Error(AppFailed(reason))`: `fold` failed
/// - `Error(CopyNotStarted(completed))`: the SQL was not a
///   `COPY ... TO STDOUT`; `completed` holds what ran instead
/// - `Error(CopyRefused(report, status))`: the server refused the COPY
/// - `Error(CopyUnencodable(error))`: the SQL cannot be written
/// - `Error(CopyNotConnected(error))`: a supervised process has not
///   connected yet
/// - `Error(CopyFailed(failure))`: the deadline passed, or the request
///   failed on its connection
pub fn copy_to(
  statement: Statement(text),
  deadline: RequestDeadline,
  initial: value,
  connection: Connection(text),
  run fold: fn(value, BitArray) -> Result(value, reason),
) -> Result(value, CopyError(reason, text)) {
  {
    use <-
      traced(
        statement,
        set_recorded_text(statement, connection.session_text),
        _,
        connection,
        run: copy_ending,
      )
    use sender <- run_with_sender(deadline, connection)
    use Nil <- try(start_copy(sender, CopyTo, statement.sql, deadline))
    parse_rows(sender, initial, fold)
  }
  |> result.map(get_copy_to_value)
}

/// Runs `copy` with a new sender, and turns the sender's pushes off after
/// it, on every path, so no push stays in the caller's mailbox.
fn run_with_sender(
  deadline: RequestDeadline,
  connection: Connection(text),
  run copy: fn(CopySender(text)) -> Result(value, CopyError(reason, text)),
) -> Result(value, CopyError(reason, text)) {
  let sender =
    CopySender(
      connection:,
      id: new(),
      wait: extend(deadline, by: connection.reply_margin_milliseconds),
      pushes: start_pushes(connection.pid),
    )
  let copied = copy(sender)
  stop_pushes(sender.pushes)
  copied
}

fn start_copy(
  sender: CopySender(text),
  direction: CopyDirection,
  sql: text,
  deadline: RequestDeadline,
) -> Result(Nil, CopyError(reason, text)) {
  let caller = self()
  call(
    request_message(
      CopyRequest(sender.id, direction, sql, caller, sender.pushes, _),
      deadline,
      _,
    ),
    extend(deadline, by: sender.connection.reply_margin_milliseconds),
    sender.connection,
  )
  |> copy_started
  |> map_error(stop_copy_stream(sender, _))
}

fn copy_started(
  called: Result(Result(Nil, CopyStartError(text)), RequestFailure(text)),
) -> Result(Nil, CopyError(reason, text)) {
  case called {
    Ok(started) -> map_error(started, copy_start_error)
    Error(failure) -> Error(CopyFailed(failure))
  }
}

fn copy_start_error(error: CopyStartError(text)) -> CopyError(reason, text) {
  case error {
    StartRefused(RefusedWithFailure(failure)) -> CopyFailed(failure)
    StartRefused(RefusedNotConnected(error)) -> CopyNotConnected(error)
    StartUnencodable(error) -> CopyUnencodable(error)
    StartEnded(fault) -> copy_fault_error(fault)
  }
}

fn copy_fault_error(fault: CopyFault(text)) -> CopyError(reason, text) {
  case fault {
    CopyFaultFailed(failure) -> CopyFailed(failure)
    CopyFaultRefused(report, status) -> CopyRefused(report, status)
    CopyFaultNotStarted(completed) -> CopyNotStarted(completed)
  }
}

/// Tells the connection process of the COPY of `sender`. A notice needs
/// no answer.
fn notify(sender: CopySender(text), notice: CopyNotice) -> Nil {
  send(sender.connection.subject, CopyNotice(sender.id, notice))
}

/// Waits for the next push of the COPY of `sender`. The wait ends with a
/// push, with the end of the connection process, or after the wait of the
/// sender.
fn get_next_push(
  sender: CopySender(text),
) -> Result(CopyPush(text), CopyError(reason, text)) {
  handle_push(sender.pushes, sender.wait)
  |> map_error(handle_call_error)
  |> map_error(CopyFailed)
}

/// The caller stops: the connection process ends the COPY, if it still
/// runs, and drops its end.
fn stop_copy_stream(
  sender: CopySender(text),
  error: CopyError(reason, text),
) -> CopyError(reason, text) {
  notify(sender, CallerLeft)
  error
}

/// Folds each row that the process pushes, up to the end of the COPY.
fn parse_rows(
  sender: CopySender(text),
  accumulator: value,
  fold: fn(value, BitArray) -> Result(value, reason),
) -> Result(CopyDone(value), CopyError(reason, text)) {
  case get_next_push(sender) {
    Ok(PushedRow(row:)) -> apply_fold(sender, fold(accumulator, row), fold)
    Ok(PushedEnd(result:, warning_code:)) ->
      parse_end(sender, result)
      |> result.replace(CopyDone(accumulator, warning_code))
    Error(error) -> Error(stop_copy_stream(sender, error))
  }
}

/// A fold that took its row tells the process, which reads the next row
/// only then. A fold that failed ends the COPY.
fn apply_fold(
  sender: CopySender(text),
  folded: Result(value, reason),
  fold: fn(value, BitArray) -> Result(value, reason),
) -> Result(CopyDone(value), CopyError(reason, text)) {
  case folded {
    Ok(accumulator) -> {
      notify(sender, RowTaken)
      parse_rows(sender, accumulator, fold)
    }
    Error(reason) -> stop_copy_session(sender, AbandonCopy) |> abandoned(reason)
  }
}

/// The caller of a `COPY ... TO STDOUT` has the end: it finishes its side,
/// so the connection serves the next request.
fn parse_end(
  sender: CopySender(text),
  ended: Result(Int, CopyFault(text)),
) -> Result(Int, CopyError(reason, text)) {
  notify(sender, Finish(CompleteCopy))
  map_error(ended, copy_fault_error)
}

/// The app's function failed, and the driver ended the COPY. A server
/// refusal is the server's answer to the CopyFail, or the error that made
/// the function fail; any other error is a failure of the connection.
fn abandoned(
  ended: Result(CopyDone(Int), CopyError(reason, text)),
  reason: reason,
) -> Result(CopyDone(value), CopyError(reason, text)) {
  case ended {
    Ok(_count) | Error(CopyRefused(..)) -> Error(AppFailed(reason))
    Error(AppFailed(..) as error)
    | Error(CopyFailed(..) as error)
    | Error(CopyNotConnected(..) as error)
    | Error(CopyUnencodable(..) as error)
    | Error(CopyNotStarted(..) as error) -> Error(error)
  }
}

/// Ends the caller's side of the COPY, and waits for the end that the
/// process pushes. The wait ends with the end, with the end of the
/// connection process, or after the wait of the sender.
fn stop_copy_session(
  sender: CopySender(text),
  ending: CopyEnding,
) -> Result(CopyDone(Int), CopyError(reason, text)) {
  notify(sender, Finish(ending))
  case handle_end(sender.pushes, sender.wait) {
    Ok(#(ended, warning_code)) ->
      ended
      |> result.map(CopyDone(_, warning_code))
      |> map_error(copy_fault_error)
    Error(failure) ->
      Error(stop_copy_stream(sender, CopyFailed(handle_call_error(failure))))
  }
}

fn get_copy_from_value(done: CopyDone(Int)) {
  done.value
}

fn get_copy_to_value(done: CopyDone(value)) {
  done.value
}
