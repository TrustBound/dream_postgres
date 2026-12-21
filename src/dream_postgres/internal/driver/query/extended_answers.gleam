//// The answers of the server in the Extended Query flow: ParseComplete,
//// ParameterDescription, RowDescription, BindComplete, CloseComplete and the
//// rows of Execute.

import dream_postgres/internal/driver/message.{
  type BackendMessage, BindComplete, CloseComplete, CommandComplete, DataRow,
  EmptyQueryResponse, NoData, ParameterDescriptions, ParseComplete,
  ReadyForQuery, RowDescription,
}
import dream_postgres/internal/driver/query/copy_answers.{copy_answer}
import dream_postgres/internal/driver/query/machine.{
  type Machine, type Transition, Machine, Ready, advance, get_wait_with,
  unexpected,
}
import dream_postgres/internal/driver/query/result_rows.{
  add_row, get_with_columns, handle_command_completion,
  handle_statement_completion,
}
import dream_postgres/internal/driver/query/step.{
  type UnexpectedMessage, ReadingSimpleQueryRows,
}
import gleam/result.{map}

pub fn parse_answer(
  machine: Machine(text),
  message: BackendMessage(text),
) -> Result(Transition(text), UnexpectedMessage(text)) {
  case message {
    ParseComplete -> Ok(get_wait_with(advance(machine)))
    _ -> unexpected(machine, message)
  }
}

pub fn create_parameter_answer(
  machine: Machine(text),
  message: BackendMessage(text),
) -> Result(Transition(text), UnexpectedMessage(text)) {
  case message {
    ParameterDescriptions(parameters:) ->
      Ok(get_wait_with(advance(Machine(..machine, parameters:))))
    _ -> unexpected(machine, message)
  }
}

pub fn create_columns_answer(
  machine: Machine(text),
  message: BackendMessage(text),
) -> Result(Transition(text), UnexpectedMessage(text)) {
  case message {
    RowDescription(columns:) ->
      Ok(get_wait_with(advance(get_with_columns(machine, columns))))
    NoData -> Ok(get_wait_with(advance(get_with_columns(machine, []))))
    _ -> unexpected(machine, message)
  }
}

pub fn create_close_answer(
  machine: Machine(text),
  message: BackendMessage(text),
) -> Result(Transition(text), UnexpectedMessage(text)) {
  case message {
    CloseComplete -> Ok(get_wait_with(advance(machine)))
    _ -> unexpected(machine, message)
  }
}

pub fn create_bind_answer(
  machine: Machine(text),
  message: BackendMessage(text),
) -> Result(Transition(text), UnexpectedMessage(text)) {
  case message {
    BindComplete -> Ok(get_wait_with(advance(machine)))
    _ -> unexpected(machine, message)
  }
}

/// The answers to an Execute, which end with exactly one of
/// CommandComplete, EmptyQueryResponse, ErrorResponse or the start of a
/// COPY. An empty query gives the empty tag and the count 0.
pub fn create_execute_answer(
  machine: Machine(text),
  message: BackendMessage(text),
) -> Result(Transition(text), UnexpectedMessage(text)) {
  case message {
    DataRow(values:) -> add_row(machine, values)
    CommandComplete(tag:) ->
      handle_command_completion(machine, tag)
      |> map(advance)
      |> map(get_wait_with)
    EmptyQueryResponse -> Ok(get_wait_with(advance(machine)))
    _ -> copy_answer(machine, message)
  }
}

pub fn create_statement_answer(
  machine: Machine(text),
  message: BackendMessage(text),
) -> Result(Transition(text), UnexpectedMessage(text)) {
  case message {
    RowDescription(columns:) -> handle_statement_description(machine, columns)
    CommandComplete(tag:) -> handle_statement_completion(machine, tag)
    EmptyQueryResponse -> Ok(get_wait_with(machine))
    ReadyForQuery(status:) -> Ok(Ready(status:, machine:))
    _ -> copy_answer(machine, message)
  }
}

fn handle_statement_description(
  machine: Machine(text),
  columns: List(message.ResultColumn(text)),
) {
  let described = get_with_columns(machine, columns)
  Ok(get_wait_with(Machine(..described, phase: ReadingSimpleQueryRows)))
}
