//// Request failures of a driver connection that need more than one
//// constructor, for the tests of the client reason of each driver error.

import dream_postgres/internal/driver/connection/event.{ProtocolViolation}
import dream_postgres/internal/driver/connection/outcome.{
  UndecodableMessage, UnexpectedServerMessage,
}
import dream_postgres/internal/driver/connection/request_failure.{
  type RequestFailure, ConnectionEnded,
}
import dream_postgres/internal/driver/message.{
  type BackendMessage, type ProtocolError, NoData,
}
import dream_postgres/internal/driver/query/step.{
  type Phase, ReadingExecuteRows, UnexpectedMessage,
}

/// A message from the server that the driver cannot decode.
///
/// ## Example
///
/// ```gleam
/// driver_errors.undecodable_message(message.UnknownMessageType(33))
/// ```
pub fn undecodable_message(
  protocol_error: ProtocolError,
) -> RequestFailure(String) {
  ConnectionEnded(ProtocolViolation(UndecodableMessage(protocol_error)))
}

/// A message from the server that comes while the driver reads the rows of
/// an Execute.
///
/// ## Example
///
/// ```gleam
/// driver_errors.unexpected_message(message.BindComplete)
/// ```
pub fn unexpected_message(
  backend_message: BackendMessage(String),
) -> RequestFailure(String) {
  unexpected(backend_message, ReadingExecuteRows)
}

/// A NoData message from the server that comes in the phase `phase` of a
/// query.
///
/// ## Example
///
/// ```gleam
/// driver_errors.unexpected_message_in_phase(query_step.AwaitingBindComplete)
/// ```
pub fn unexpected_message_in_phase(phase: Phase) -> RequestFailure(String) {
  unexpected(NoData, phase)
}

fn unexpected(
  backend_message: BackendMessage(String),
  phase: Phase,
) -> RequestFailure(String) {
  ConnectionEnded(
    ProtocolViolation(
      UnexpectedServerMessage(
        UnexpectedMessage(
          message: backend_message,
          phase:,
          asynchronous_messages: [],
        ),
      ),
    ),
  )
}
