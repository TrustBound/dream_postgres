//// The answers of the server in the Simple Query flow.

import dream_postgres/internal/driver/message.{
  type BackendMessage, CommandComplete, DataRow,
}
import dream_postgres/internal/driver/query/machine.{
  type Machine, type Transition, unexpected,
}
import dream_postgres/internal/driver/query/result_rows.{
  add_row, handle_statement_completion,
}
import dream_postgres/internal/driver/query/step.{type UnexpectedMessage}

pub fn create_simple_query_row_answer(
  machine: Machine(text),
  message: BackendMessage(text),
) -> Result(Transition(text), UnexpectedMessage(text)) {
  case message {
    DataRow(values:) -> add_row(machine, values)
    CommandComplete(tag:) -> handle_statement_completion(machine, tag)
    _ -> unexpected(machine, message)
  }
}
