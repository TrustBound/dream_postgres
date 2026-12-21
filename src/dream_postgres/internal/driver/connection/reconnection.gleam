//// Losing the connection, and connecting again after a backoff.

import dream_postgres/internal/driver/connection/backoff.{create_backoff_wait}
import dream_postgres/internal/driver/connection/copy_process.{handle_copy_loss}
import dream_postgres/internal/driver/connection/event.{
  type ConnectionEnd, type ConnectionEvent, type LossReason, Disconnected,
  ServerStoppedReading, SocketFailed,
}
import dream_postgres/internal/driver/connection/process_message.{ReconnectNow}
import dream_postgres/internal/driver/connection/refusal.{
  handle_running_refusal, handle_ticket_refusal,
}
import dream_postgres/internal/driver/connection/request_deadline.{stop_current}
import dream_postgres/internal/driver/connection/request_failure.{
  type RequestFailure, ConnectionEnded, RefusedWithFailure,
}
import dream_postgres/internal/driver/connection/settings.{ConnectionConfig}
import dream_postgres/internal/driver/connection/state.{
  type State, Lost, Open, State,
}
import dream_postgres/internal/driver/sink.{
  type Delivery, Delivered, MapFailed, deliver,
}
import dream_postgres/internal/driver/transaction.{new_tracker}
import dream_postgres/internal/driver/transport.{
  type Connection, type SendError, SendFailed, SendTimedOut, close,
}
import gleam/erlang/process.{send_after}
import gleam/list.{each, reverse}
import gleam/option.{None, Some, map}

/// The connection is lost: the socket closes, the running request and
/// every waiting one fail with the error, the subscriber hears of it, and
/// a reconnect follows after the first delay of the backoff.
pub fn lose(
  state: State(text),
  end: ConnectionEnd(text),
  socket: Connection,
) -> State(text) {
  stop_link(state, socket, running_error: ConnectionEnded(end), end:)
}

/// Ends the link. The running request, and a COPY that runs, fail with
/// `running_error`. The waiting requests and the requests that come while
/// the link is lost get `ConnectionEnded(end)`, and the subscriber gets
/// `Disconnected(end)`.
pub fn stop_link(
  state: State(text),
  socket: Connection,
  running_error running_error: RequestFailure(text),
  end end: ConnectionEnd(text),
) -> State(text) {
  let refusal = RefusedWithFailure(ConnectionEnded(end))
  close(socket)
  map(state.running, handle_running_refusal(_, running_error))
  each(reverse(state.waiting), handle_ticket_refusal(_, refusal))
  let state = tell(state, Disconnected(end))
  start_reconnect_timer(state, 0, 0)
  State(
    ..stop_current(state),
    link: Lost(refusal),
    running: None,
    waiting: [],
    tracker: new_tracker(),
    copy: handle_copy_loss(state, running_error),
  )
}

/// Sends the event through the events sink, if the process has one.
pub fn tell(state: State(text), event: ConnectionEvent(text)) -> State(text) {
  case state.config.events {
    Some(events) -> deliver(events, event) |> add_events(state, _)
    None -> state
  }
}

pub fn start_reconnect_timer(
  state: State(text),
  attempt: Int,
  previous_wait_milliseconds: Int,
) -> Nil {
  let wait =
    create_backoff_wait(
      state.config.reconnect,
      attempt,
      previous_wait_milliseconds,
    )
  send_after(state.subject, wait, ReconnectNow(attempt, wait))
  Nil
}

pub fn handle_connected_loss(
  state: State(text),
  end: ConnectionEnd(text),
  socket: Connection,
) -> State(text) {
  case state.link {
    Open(..) -> lose(state, end, socket)
    Lost(..) -> state
  }
}

pub fn run_loss_delivery(error: SendError) -> LossReason {
  case error {
    SendTimedOut -> ServerStoppedReading
    SendFailed(error) -> SocketFailed(error)
  }
}

/// An events sink whose map crashed is dropped.
fn add_events(state: State(text), delivery: Delivery) -> State(text) {
  case delivery {
    Delivered -> state
    MapFailed ->
      State(..state, config: ConnectionConfig(..state.config, events: None))
  }
}
