//// The rows and the command results of a statement: RowDescription, DataRow and
//// CommandComplete.

import dream_postgres/internal/driver/message.{
  type Format, type ResultColumn, BinaryFormat, CommandComplete, DataRow,
  TextFormat,
}
import dream_postgres/internal/driver/query/machine.{
  type CellFormats, type Machine, type Transition, BoundFormats, ColumnFormats,
  Machine, command_result, get_wait_with, unexpected,
}
import dream_postgres/internal/driver/query/step.{
  type UnexpectedMessage, AwaitingStatementResult, StatementResult,
}
import dream_postgres/raw.{type Cell, type ColumnDescription, Binary, Null, Text}
import gleam/bool.{guard}
import gleam/int.{parse}
import gleam/list.{contains, last, map, strict_zip}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}
import gleam/string.{split, split_once}

/// The commands whose tag ends with a row count (docs, "CommandComplete").
const counted_commands = [
  "INSERT", "UPDATE", "DELETE", "MERGE", "SELECT", "MOVE", "FETCH", "COPY",
]

pub fn get_with_columns(
  machine: Machine(text),
  columns: List(ResultColumn(text)),
) -> Machine(text) {
  Machine(
    ..machine,
    columns: map(columns, column_description),
    cell_formats: ColumnFormats(map(columns, column_format)),
  )
}

pub fn add_row(
  machine: Machine(text),
  values: List(Option(BitArray)),
) -> Result(Transition(text), UnexpectedMessage(text)) {
  case get_row_cells(values, machine.cell_formats) {
    Ok(row) ->
      Ok(get_wait_with(Machine(..machine, rows: [row, ..machine.rows])))
    Error(Nil) -> unexpected(machine, DataRow(values:))
  }
}

/// Keeps the tag and its row count. A tag whose count is not a number is
/// an error.
pub fn handle_command_completion(
  machine: Machine(text),
  tag: String,
) -> Result(Machine(text), UnexpectedMessage(text)) {
  case get_row_count(tag) {
    Ok(count) -> Ok(Machine(..machine, tag:, count:))
    Error(Nil) -> unexpected(machine, CommandComplete(tag:))
  }
}

/// Ends one statement of a simple query: its result joins the others, and the
/// next statement starts with no columns and no rows.
pub fn handle_statement_completion(
  machine: Machine(text),
  tag: String,
) -> Result(Transition(text), UnexpectedMessage(text)) {
  use completed <- result.map(handle_command_completion(machine, tag))
  let statement =
    StatementResult(
      columns: completed.columns,
      result: command_result(completed),
    )
  Machine(
    ..completed,
    phase: AwaitingStatementResult,
    results: [statement, ..completed.results],
    columns: [],
    cell_formats: ColumnFormats([]),
    rows: [],
  )
  |> get_wait_with
}

fn column_description(column: ResultColumn(text)) -> ColumnDescription(text) {
  column.column
}

fn column_format(column: ResultColumn(text)) -> Format {
  column.format
}

/// Tags each value of a row with the format of its column. A row with
/// another number of values than the formats give is an error.
fn get_row_cells(
  values: List(Option(BitArray)),
  cell_formats: CellFormats,
) -> Result(List(Cell), Nil) {
  case cell_formats {
    BoundFormats([]) -> Ok(map(values, create_cell(_, TextFormat)))
    BoundFormats([format]) -> Ok(map(values, create_cell(_, format)))
    BoundFormats(formats) | ColumnFormats(formats) ->
      strict_zip(values, formats)
      |> result.map(map(_, create_paired_cell))
  }
}

fn create_paired_cell(value_and_format: #(Option(BitArray), Format)) -> Cell {
  create_cell(value_and_format.0, value_and_format.1)
}

fn create_cell(value: Option(BitArray), format: Format) -> Cell {
  case value, format {
    None, _ -> Null
    Some(bytes), BinaryFormat -> Binary(bytes)
    Some(bytes), TextFormat -> Text(bytes)
  }
}

/// The row count of a command tag: its last number for the commands that
/// the docs list under "CommandComplete", else 0.
fn get_row_count(tag: String) -> Result(Int, Nil) {
  case split_once(tag, " ") {
    Ok(#(command, numbers)) -> get_counted_rows(command, numbers)
    Error(Nil) -> get_counted_rows(tag, "")
  }
}

fn get_counted_rows(command: String, numbers: String) -> Result(Int, Nil) {
  use <- guard(!contains(counted_commands, command), Ok(0))
  numbers
  |> split(" ")
  |> last
  |> try(parse)
}
