//// An attempt to connect again: it opens the socket, logs in, and goes on to
//// the waiting requests.

import dream_postgres/internal/driver/connection/event.{
  ReconnectFailed, Reconnected,
}
import dream_postgres/internal/driver/connection/reconnection.{
  start_reconnect_timer, tell,
}
import dream_postgres/internal/driver/connection/running_request.{
  handle_messages,
}
import dream_postgres/internal/driver/connection/session_state.{connected_state}
import dream_postgres/internal/driver/connection/startup.{start_session}
import dream_postgres/internal/driver/connection/state.{type State}

/// Each `ReconnectNow` comes from one loss or one failed attempt, while
/// the link is lost, so the process connects only when it has no socket.
pub fn reconnect(
  state: State(text),
  attempt: Int,
  previous_wait_milliseconds: Int,
) -> State(text) {
  case start_session(state.config) {
    Ok(session) ->
      tell(state, Reconnected) |> connected_state(session) |> handle_messages
    Error(connect_error) -> {
      let state = tell(state, ReconnectFailed(connect_error))
      start_reconnect_timer(state, attempt + 1, previous_wait_milliseconds)
      state
    }
  }
}
