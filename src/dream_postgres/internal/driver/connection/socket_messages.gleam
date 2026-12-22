//// The messages of the socket: the bytes that the server sends, also while the
//// connection is idle.

import dream_postgres/error.{ClosedByServer}
import dream_postgres/internal/driver/connection/copy_process.{paused}
import dream_postgres/internal/driver/connection/event.{
  ConnectionLost, SocketFailed,
}
import dream_postgres/internal/driver/connection/reconnection.{lose}
import dream_postgres/internal/driver/connection/running_request.{
  handle_messages, handle_socket_error, join_bytes,
}
import dream_postgres/internal/driver/connection/state.{
  type State, Lost, Open, State,
}
import dream_postgres/internal/driver/transport.{
  type Connection, type SocketEvent, BytesReceived, NotThisSocket, SocketEnded,
  socket_event,
}
import gleam/bool.{guard}
import gleam/dynamic.{type Dynamic}
import gleam/result.{map_error}

pub fn handle_socket_message(
  state: State(text),
  socket_message: Dynamic,
) -> State(text) {
  case state.link {
    Open(socket:, bytes:) ->
      get_socket_event(
        state,
        bytes,
        socket_event(socket_message, socket),
        socket,
      )
    Lost(..) -> state
  }
}

pub fn load_next_message(state: State(text)) -> State(text) {
  use <- guard(paused(state), state)
  case state.link {
    Open(socket:, ..) ->
      transport.load_next_message(socket)
      |> map_error(SocketFailed)
      |> handle_socket_error(state, _, socket)
    Lost(..) -> state
  }
}

fn get_socket_event(
  state: State(text),
  bytes: BitArray,
  event: SocketEvent,
  socket: Connection,
) -> State(text) {
  case event {
    BytesReceived(more) ->
      State(..state, link: Open(socket, join_bytes(bytes, more)))
      |> handle_messages
      |> load_next_message
    SocketEnded ->
      lose(state, ConnectionLost(SocketFailed(ClosedByServer)), socket)
    transport.SocketFailed(error) ->
      lose(state, ConnectionLost(SocketFailed(error)), socket)
    NotThisSocket -> state
  }
}
