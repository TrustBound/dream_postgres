//// The deadline of a request passed: the cancel, and the end of the cancel.

import dream_postgres/internal/driver/connection/cancel.{
  apply_to_current, handle_deadline_loss, start_cancel,
}
import dream_postgres/internal/driver/connection/copy_end.{stop_running_copy}
import dream_postgres/internal/driver/connection/process_message.{
  type CancelFailure,
}
import dream_postgres/internal/driver/connection/request_deadline.{stop_waiting}
import dream_postgres/internal/driver/connection/running_request.{
  run_next_request,
}
import dream_postgres/internal/driver/connection/state.{
  type Current, type State, Current, Open, State,
}
import dream_postgres/internal/driver/query/copy_step.{
  stop_at_deadline, stop_copy_exchange,
}
import dream_postgres/internal/driver/transport.{type Connection}
import gleam/option.{Some}

/// The deadline of a waiting request ends it at once. The deadline of the
/// running request sends a cancel on a new socket, with the TLS settings
/// of the connection. A session with no cancel key cannot cancel, so its
/// connection is closed and replaced.
///
/// A COPY that runs takes no more chunks. A `COPY ... FROM STDIN` gets
/// both the cancel and, once the cancel is done, a CopyFail, because each
/// covers a case that the other does not: the cancel stops a server that
/// is busy with rows it received already (triggers, indexes, constraint
/// checks), and the CopyFail ends a COPY whose server waits for data,
/// where it does not act on a cancel. The rest of a
/// `COPY ... TO STDOUT` is read and dropped at once, because the server
/// acts on a cancel only between rows, never while it waits to write a row
/// that the caller did not take. A COPY that the server ended already
/// waits for its caller, with its own result.
pub fn handle_deadline(state: State(text), id: Int) -> State(text) {
  case state.current, state.running, state.link {
    Some(current), Some(_running), Open(socket:, ..) if current.id == id ->
      start_cancel(state, current, socket)
      |> stop_running_copy(stop_at_deadline)
    _, _, _ -> stop_waiting(state, id)
  }
}

/// A cancel that the server took lets the request end. A cancel that could
/// not reach the server leaves the statement running, so the connection
/// is closed and replaced.
pub fn handle_cancel_completion(
  state: State(text),
  id: Int,
  cancel_result: Result(Nil, CancelFailure),
) -> State(text) {
  case cancel_result {
    Ok(Nil) -> apply_to_current(state, id, set_cancel_done)
    Error(_unreached) -> apply_to_current(state, id, handle_deadline_loss)
  }
}

/// A cancel that did not end in time leaves the connection in an unknown
/// state, so it is closed and replaced.
pub fn handle_cancel_timeout(state: State(text), id: Int) -> State(text) {
  apply_to_current(state, id, handle_deadline_loss)
}

/// A `COPY ... FROM STDIN` that still runs gets its CopyFail only now.
/// The server ignores a cancel while it waits for CopyData, and it drops
/// a pending cancel when a statement fails. A CopyFail sent before the
/// server took the cancel could end the COPY first, and leave the cancel
/// to stop the next statement.
fn set_cancel_done(
  state: State(text),
  current: Current,
  _socket: Connection,
) -> State(text) {
  State(..state, current: Some(Current(..current, cancel_done: True)))
  |> stop_running_copy(stop_copy_exchange)
  |> run_next_request
}
