//// A message of the server while no request runs: a parameter change, a notice,
//// or a notification is kept, and any other message ends the connection.

import dream_postgres/internal/driver/connection/event.{
  ProtocolViolation, ServerEndedConnection,
}
import dream_postgres/internal/driver/connection/notices.{
  add_asynchronous_messages,
}
import dream_postgres/internal/driver/connection/outcome.{UnexpectedIdleMessage}
import dream_postgres/internal/driver/connection/reconnection.{lose}
import dream_postgres/internal/driver/connection/state.{type State, State}
import dream_postgres/internal/driver/message.{
  type BackendEvent, ErrorResponse, NoticeResponse, NotificationResponse,
  ParameterStatus, Reply,
}
import dream_postgres/internal/driver/query/step.{Notice, Notification}
import dream_postgres/internal/driver/transport.{type Connection}
import gleam/dict.{insert}

/// A message between requests: a parameter change, a notice, a
/// notification, or the error that ends the session.
pub fn handle_idle_message(
  state: State(text),
  message: BackendEvent(text),
  socket: Connection,
) -> State(text) {
  case message {
    Reply(ParameterStatus(name:, value:)) ->
      State(..state, parameters: insert(state.parameters, name, value))
    NoticeResponse(report) -> add_asynchronous_messages(state, Notice(report))
    Reply(NotificationResponse(process_id:, channel:, payload:)) ->
      add_asynchronous_messages(
        state,
        Notification(process_id, channel, payload),
      )
    Reply(ErrorResponse(report)) ->
      lose(state, ServerEndedConnection(report), socket)
    Reply(response) ->
      lose(state, ProtocolViolation(UnexpectedIdleMessage(response)), socket)
  }
}
