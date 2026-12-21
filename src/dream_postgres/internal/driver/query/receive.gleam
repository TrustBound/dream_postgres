//// One message of the server in a step: the phase of the step picks the answer.

import dream_postgres/internal/driver/message.{
  type BackendEvent, type BackendMessage, ErrorResponse, NoticeResponse,
  NotificationResponse, ParameterStatus, ReadyForQuery, Reply,
}
import dream_postgres/internal/driver/query/copy_answers.{
  copy_end_answer, copy_out_answer,
}
import dream_postgres/internal/driver/query/extended_answers.{
  create_bind_answer, create_close_answer, create_columns_answer,
  create_execute_answer, create_parameter_answer, create_statement_answer,
  parse_answer,
}
import dream_postgres/internal/driver/query/machine.{
  type Machine, type Transition, Ready, create_server_error, keep, unexpected,
}
import dream_postgres/internal/driver/query/simple_query_answers.{
  create_simple_query_row_answer,
}
import dream_postgres/internal/driver/query/step.{
  type UnexpectedMessage, AwaitingBindComplete, AwaitingCloseComplete,
  AwaitingCopyComplete, AwaitingParameterDescription, AwaitingParseComplete,
  AwaitingPortalColumns, AwaitingReadyForQuery, AwaitingReadyForQueryAfterError,
  AwaitingStatementColumns, AwaitingStatementResult, CopyingIn, Notice,
  Notification, ParameterChanged, ReadingCopyOut, ReadingExecuteRows,
  ReadingSimpleQueryRows,
}

/// Takes the messages that every phase allows, then gives the others to
/// the handler of the phase.
pub fn receive(
  machine: Machine(text),
  message: BackendEvent(text),
) -> Result(Transition(text), UnexpectedMessage(text)) {
  case message {
    Reply(ParameterStatus(name:, value:)) ->
      Ok(keep(machine, ParameterChanged(name:, value:)))
    NoticeResponse(report:) -> Ok(keep(machine, Notice(report:)))
    Reply(NotificationResponse(process_id:, channel:, payload:)) ->
      Ok(keep(machine, Notification(process_id:, channel:, payload:)))
    Reply(ErrorResponse(report:)) -> create_server_error(machine, report)
    Reply(response) -> handle_phase_message(machine, response)
  }
}

fn create_ready_answer(
  machine: Machine(text),
  message: BackendMessage(text),
) -> Result(Transition(text), UnexpectedMessage(text)) {
  case message {
    ReadyForQuery(status:) -> Ok(Ready(status:, machine:))
    _ -> unexpected(machine, message)
  }
}

fn handle_phase_message(
  machine: Machine(text),
  message: BackendMessage(text),
) -> Result(Transition(text), UnexpectedMessage(text)) {
  case machine.phase {
    AwaitingParseComplete -> parse_answer(machine, message)
    AwaitingParameterDescription -> create_parameter_answer(machine, message)
    AwaitingStatementColumns | AwaitingPortalColumns ->
      create_columns_answer(machine, message)
    AwaitingBindComplete -> create_bind_answer(machine, message)
    AwaitingCloseComplete -> create_close_answer(machine, message)
    ReadingExecuteRows -> create_execute_answer(machine, message)
    AwaitingStatementResult -> create_statement_answer(machine, message)
    ReadingSimpleQueryRows -> create_simple_query_row_answer(machine, message)
    ReadingCopyOut -> copy_out_answer(machine, message)
    AwaitingCopyComplete | CopyingIn -> copy_end_answer(machine, message)
    AwaitingReadyForQuery | AwaitingReadyForQueryAfterError ->
      create_ready_answer(machine, message)
  }
}
