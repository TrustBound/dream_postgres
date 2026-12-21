//// Send server values through the same row readers an application uses.

import dream_errors.{type Error, get_cause}
import dream_postgres/codec.{type Codec}
import dream_postgres/error.{
  type PostgresError, type Reason, ColumnTypeMismatch, InterceptorFailed,
}
import dream_postgres/interceptor.{StatementAnswer}
import dream_postgres/pool.{add_connection_interceptor, stop_pool}
import dream_postgres/query.{all, one, query}
import dream_postgres/raw.{
  type Cell, type TypeDescription, CommandResult, StatementDescription,
}
import dream_postgres/row.{type Row, single}
import fixtures/described_column.{type DescribedColumn, new}
import fixtures/interceptors.{answer_with}
import fixtures/no_database.{connection}
import fixtures/type_catalog
import gleam/int.{to_string}
import gleam/list.{append, length, map}
import gleam/result.{map_error}

/// Read a single cell of the server's declared type.
pub fn read_cell(
  codec: Codec(a),
  description: TypeDescription,
  cell: Cell,
) -> Result(a, Reason) {
  read_result(single(codec), [new("value", description)], [cell])
}

/// Read an intercepted row with the public query runner.
pub fn read_result(
  reader: Row(a),
  columns: List(DescribedColumn),
  cells: List(Cell),
) -> Result(a, Reason) {
  let session = answer_cells(columns, [cells], type_catalog.all())
  let outcome = query("SELECT value") |> one(reader, session)
  stop_pool(session)
  map_error(outcome, get_reason)
}

/// Empty results still require the client's reader to accept the column type.
pub fn check_type(
  codec: Codec(a),
  description: TypeDescription,
) -> Result(Bool, Reason) {
  get_acceptance(check_columns(single(codec), [new("value", description)]))
}

/// Run the validation of the entire result set before decoding a value.
pub fn check_columns(
  reader: Row(a),
  columns: List(DescribedColumn),
) -> Result(List(a), Reason) {
  let session = answer_cells(columns, [], type_catalog.all())
  let outcome = query("SELECT value") |> all(reader, session)
  stop_pool(session)
  map_error(outcome, get_reason)
}

/// Check a type with the server's descriptions of its referenced types.
pub fn check_mapped_type(
  codec: Codec(a),
  description: TypeDescription,
  catalog: List(TypeDescription),
) -> Result(Bool, Reason) {
  let session = answer_cells([new("value", description)], [], catalog)
  let outcome = query("SELECT value") |> all(single(codec), session)
  stop_pool(session)
  get_acceptance(map_error(outcome, get_reason))
}

fn get_acceptance(result) {
  case result {
    Ok([]) -> Ok(True)
    Error(ColumnTypeMismatch(..)) -> Ok(False)
    Error(reason) -> Error(reason)
    Ok(_) -> Error(InterceptorFailed("Expected no rows"))
  }
}

fn answer_cells(columns: List(DescribedColumn), rows, catalog) {
  let fields = map(columns, fn(field) { field.column })
  let types = map(columns, fn(field) { field.type_description })
  let count = length(rows)
  let answer =
    StatementAnswer(
      description: StatementDescription(parameters: [], columns: fields),
      types: append(catalog, types),
      result: CommandResult(rows:, tag: "SELECT " <> to_string(count), count:),
    )
  add_connection_interceptor(connection(), using: answer_with(Ok(answer)))
}

fn get_reason(failure: Error(PostgresError)) {
  get_cause(failure).reason
}
