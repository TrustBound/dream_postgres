//// The loop of the connection process: one message at a time, from callers,
//// timers and the socket.

import dream_postgres/internal/driver/connection/copy_data.{
  handle_chunk_received,
}
import dream_postgres/internal/driver/connection/copy_end.{
  copy_notice, handle_caller_down,
}
import dream_postgres/internal/driver/connection/deadline_expiry.{
  handle_cancel_completion, handle_cancel_timeout, handle_deadline,
}
import dream_postgres/internal/driver/connection/deadline_timer.{start_timer}
import dream_postgres/internal/driver/connection/first_open.{
  open_first, start_first_connection,
}
import dream_postgres/internal/driver/connection/process_message.{
  type Message, type Request, type Snapshot, CallerDown, CancelFinished,
  CancelOver, CopyNotice, DeadlineReached, ExitSignal, OpenAttempt, OpenRequest,
  ReconnectNow, Request, SendChunk, Snapshot, SnapshotRequest, SocketMessage,
  StopRequest,
}
import dream_postgres/internal/driver/connection/reconnect_attempt.{reconnect}
import dream_postgres/internal/driver/connection/reply.{type ReplyTo, reply}
import dream_postgres/internal/driver/connection/running_request.{handle_request}
import dream_postgres/internal/driver/connection/socket_messages.{
  handle_socket_message,
}
import dream_postgres/internal/driver/connection/state.{
  type State, Lost, Open, State, Ticket,
}
import dream_postgres/internal/driver/deadline.{type RequestDeadline}
import dream_postgres/internal/driver/encode
import dream_postgres/internal/driver/transaction.{
  create_aborting_error, get_transaction_status as tracked_status,
}
import dream_postgres/internal/driver/transport.{
  type Connection, SendFailed, SendTimedOut, close, send,
}
import gleam/option.{type Option, None, Some, map}
import gleam/otp/actor.{type Next, continue, stop}

pub fn handle_message(
  state: State(text),
  message: Message(text),
) -> Next(State(text), Message(text)) {
  case message {
    Request(request:, deadline:) ->
      continue(create_request(state, request, deadline))
    DeadlineReached(id:) -> continue(handle_deadline(state, id))
    CancelFinished(id:, result: cancel_result) ->
      continue(handle_cancel_completion(state, id, cancel_result))
    CancelOver(id:) -> continue(handle_cancel_timeout(state, id))
    SnapshotRequest(reply_to) -> send_snapshot(reply_to, state)
    StopRequest(reply_to) -> stop_process(state, Some(reply_to))
    ExitSignal(_exit) -> stop_process(state, None)
    SocketMessage(socket_message) ->
      continue(handle_socket_message(state, socket_message))
    ReconnectNow(attempt:, previous_wait_milliseconds:) ->
      continue(reconnect(state, attempt, previous_wait_milliseconds))
    SendChunk(id:, chunk:, reply: reply_to) ->
      continue(handle_chunk_received(state, id, chunk, reply_to))
    CopyNotice(id:, notice:) -> continue(copy_notice(state, id, notice))
    CallerDown(down:) -> continue(handle_caller_down(state, down))
    OpenRequest(reply_to) -> open_first(state, reply_to)
    OpenAttempt(attempt:, previous_wait_milliseconds:) ->
      continue(start_first_connection(
        state,
        attempt,
        previous_wait_milliseconds,
      ))
  }
}

fn get_snapshot(state: State(text)) -> Snapshot(text) {
  Snapshot(
    transaction_status: tracked_status(state.tracker),
    aborted_by: create_aborting_error(state.tracker),
    parameters: state.parameters,
  )
}

/// Stops the process. A connected socket gets a Terminate first, so the
/// server ends the session cleanly.
fn stop_process(
  state: State(text),
  reply_to: Option(ReplyTo(Nil)),
) -> Next(State(text), Message(text)) {
  case state.link {
    Open(socket:, ..) -> terminate(socket)
    Lost(..) -> Nil
  }
  map(reply_to, reply(_, Nil))
  stop()
}

/// Sends Terminate and closes the socket. A socket that cannot take the
/// Terminate is broken already, so closing it is all that is left to do.
fn terminate(socket: Connection) -> Nil {
  case send(encode.terminate(), socket) {
    Ok(Nil) | Error(SendFailed(..)) | Error(SendTimedOut) -> close(socket)
  }
}

/// Gives the request its number and starts its deadline timer. A request
/// with no deadline gets no timer.
fn create_request(
  state: State(text),
  request: Request(text),
  deadline: RequestDeadline,
) -> State(text) {
  let id = state.next_id
  let timer = start_timer(state.subject, deadline, id)
  handle_request(State(..state, next_id: id + 1), Ticket(id:, request:, timer:))
}

fn send_snapshot(reply_to: ReplyTo(Snapshot(text)), state: State(text)) {
  reply(reply_to, get_snapshot(state))
  continue(state)
}
