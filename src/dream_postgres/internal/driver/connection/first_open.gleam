//// The first connect and login of a connection process, and its retries.

import dream_postgres/internal/driver/connection/backoff.{create_backoff_wait}
import dream_postgres/internal/driver/connection/event.{
  type ConnectError, ConnectFailed, Connected,
}
import dream_postgres/internal/driver/connection/process_message.{
  type Message, OpenAttempt,
}
import dream_postgres/internal/driver/connection/reconnection.{tell}
import dream_postgres/internal/driver/connection/reply.{type ReplyTo, reply}
import dream_postgres/internal/driver/connection/request_failure.{
  RefusedNotConnected,
}
import dream_postgres/internal/driver/connection/running_request.{
  handle_messages,
}
import dream_postgres/internal/driver/connection/session_state.{connected_state}
import dream_postgres/internal/driver/connection/startup.{start_session}
import dream_postgres/internal/driver/connection/state.{type State, Lost, State}
import gleam/erlang/process.{send_after}
import gleam/otp/actor.{type Next, continue, stop}

/// A first open of a supervised process. A failed one leaves the process
/// up, refusing requests as not connected, and tries again after the
/// reconnect backoff.
pub fn start_first_connection(
  state: State(text),
  attempt: Int,
  previous_wait_milliseconds: Int,
) -> State(text) {
  case start_session(state.config) {
    Ok(session) ->
      connected_state(state, session) |> tell(Connected) |> handle_messages
    Error(error) -> {
      let state = tell(state, ConnectFailed(error))
      let wait =
        create_backoff_wait(
          state.config.reconnect,
          attempt,
          previous_wait_milliseconds,
        )
      send_after(state.subject, wait, OpenAttempt(attempt + 1, wait))
      State(..state, link: Lost(RefusedNotConnected(error)))
    }
  }
}

/// The first open of the process. A process that cannot connect answers
/// with the error and stops.
pub fn open_first(
  state: State(text),
  reply_to: ReplyTo(Result(Nil, ConnectError(text))),
) -> Next(State(text), Message(text)) {
  case start_session(state.config) {
    Ok(session) -> {
      let state = connected_state(state, session) |> tell(Connected)
      reply(reply_to, Ok(Nil))
      continue(handle_messages(state))
    }
    Error(error) -> {
      reply(reply_to, Error(error))
      stop()
    }
  }
}
