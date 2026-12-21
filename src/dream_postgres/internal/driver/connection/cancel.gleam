//// The CancelRequest of a request that passed its deadline.

import dream_postgres/error.{ClosedByServer}
import dream_postgres/internal/driver/connection/event.{
  ClosedAfterDeadline, ConnectionLost,
}
import dream_postgres/internal/driver/connection/process_message.{
  type CancelFailure, type Message, CancelFinished, CancelNotAnswered,
  CancelNotSent, CancelOver, CancelUnreachable,
}
import dream_postgres/internal/driver/connection/reconnection.{stop_link}
import dream_postgres/internal/driver/connection/request_failure.{DeadlinePassed}
import dream_postgres/internal/driver/connection/settings.{type ConnectionConfig}
import dream_postgres/internal/driver/connection/state.{
  type Current, type State, Current, Open, State,
}
import dream_postgres/internal/driver/deadline.{create_deadline, get_time_left}
import dream_postgres/internal/driver/login.{type CancelKey}
import dream_postgres/internal/driver/message.{
  type BackendEvent, ErrorResponse, Reply,
}
import dream_postgres/internal/driver/transport.{
  type Connection, ReceiveFailed, close, connect, receive,
}
import gleam/bit_array.{byte_size}
import gleam/erlang/process.{type Subject, send_after, spawn_unlinked}
import gleam/option.{None, Some}
import gleam/result.{map_error, try}

/// Acts on the request `id` while it is the current one of a connected
/// session. A message about a request that ended already changes nothing.
pub fn apply_to_current(
  state: State(text),
  id: Int,
  action: fn(State(text), Current, Connection) -> State(text),
) -> State(text) {
  case state.current, state.link {
    Some(current), Open(socket:, ..) if current.id == id ->
      action(state, current, socket)
    _, _ -> state
  }
}

/// The request whose deadline passed fails with `DeadlinePassed`. The
/// others fail because the process closed the connection after it.
pub fn handle_deadline_loss(
  state: State(text),
  _current: Current,
  socket: Connection,
) -> State(text) {
  stop_link(
    state,
    socket,
    running_error: DeadlinePassed(cancelled: False),
    end: ConnectionLost(ClosedAfterDeadline),
  )
}

pub fn start_cancel(
  state: State(text),
  current: Current,
  socket: Connection,
) -> State(text) {
  let state =
    State(..state, current: Some(Current(..current, deadline_passed: True)))
  case state.cancel_key {
    Some(key) -> {
      spawn_unlinked(fn() {
        cancel(state.config, key, state.subject, current.id)
      })
      let delay = state.config.cancel_timeout_milliseconds
      send_after(state.subject, delay, CancelOver(current.id))
      state
    }
    None -> handle_deadline_loss(state, current, socket)
  }
}

/// The server confirms a cancel with the error 57014.
pub fn handle_cancel_answer(
  state: State(text),
  message: BackendEvent(text),
) -> State(text) {
  case message, state.current {
    Reply(ErrorResponse(report)), Some(current) if current.deadline_passed ->
      State(
        ..state,
        current: Some(
          Current(..current, cancel_confirmed: report.code == "57014"),
        ),
      )
    _, _ -> state
  }
}

/// Opens a new connection with the same settings, sends the CancelRequest,
/// and waits until the server closes it, which it does after the cancel.
/// It runs in its own process, so the connection process goes on reading.
fn cancel(
  config: ConnectionConfig(text),
  key: CancelKey,
  owner: Subject(Message(text)),
  id: Int,
) -> Nil {
  process.send(owner, CancelFinished(id, run_cancel(config, key)))
}

// The decoder accepts an unsigned 32-bit PID and 4 through 256 secret
// bytes. The length includes its own four bytes, the code and the PID.
fn serialize_cancel(key: CancelKey) {
  let size = 12 + byte_size(key.secret_key)
  <<size:32, 1234:16, 5678:16, key.process_id:32, key.secret_key:bits>>
}

fn run_cancel(
  config: ConnectionConfig(text),
  key: CancelKey,
) -> Result(Nil, CancelFailure) {
  let request = serialize_cancel(key)
  // The cancel process ends within half the cancel timeout: its connect
  // and its wait for the server to close the cancel connection, which the
  // server does once it took the cancel, share that one deadline. So a
  // cancel that never gets an answer fails before the timeout of the
  // request.
  let cancel_deadline = create_deadline(config.cancel_timeout_milliseconds / 2)
  use socket <- try(
    connect(config.transport, cancel_deadline)
    |> map_error(CancelUnreachable),
  )
  let sent = transport.send(request, socket)
  let closed = receive(get_time_left(cancel_deadline), socket)
  close(socket)
  use Nil <- try(sent |> map_error(CancelNotSent))
  case closed {
    Ok(_bytes) | Error(ReceiveFailed(ClosedByServer)) -> Ok(Nil)
    Error(error) -> Error(CancelNotAnswered(error))
  }
}
