//// The COPY client over loopback, including malformed binary streams
//// and observations of the SQL and raw tuple data it sends.

import dream_errors.{type Error, get_cause}
import dream_postgres/codec.{bytea, field, int, nullable, text}
import dream_postgres/copy.{run_copy_from, run_copy_to}
import dream_postgres/error.{type PostgresError, type Reason, InterceptorFailed}
import dream_postgres/interceptor.{type Request}
import dream_postgres/pool.{add_connection_interceptor, stop_pool}
import dream_postgres/query.{query}
import dream_postgres/raw.{type Cell, Binary, Null, StatementDescription}
import dream_postgres/row.{column, row}
import dream_postgres/table.{table}
import driver/proxy.{Export, Import, read_copy, watch_copy}
import fixtures/column_description.{new}
import fixtures/copy_streams.{stream}
import fixtures/no_database.{connection}
import fixtures/query_peer.{describe_statement, run_script}
import gleam/bit_array.{byte_size, concat, to_string}
import gleam/list.{length, map, repeat, reverse}
import gleam/option.{type Option, None, Some}
import gleam/result.{map_error, replace_error, try}
import gleam/string.{inspect}

/// Return the real SQL of the intercepted COPY request.
pub fn read_insert_sql(target, columns) {
  let pool = connection()
  let source = add_connection_interceptor(pool, using: refuse_with_sql)
  let result =
    run_copy_from(source, into: target, columns:, rows: [], write: empty_fields)
  stop_pool(pool)
  case result {
    Error(failure) -> read_sql(get_cause(failure).reason)
    Ok(_) -> Error("Expected the interceptor to reject COPY")
  }
}

/// Read the actual SQL in the Parse message, after the driver wraps SELECT.
pub fn read_export_sql() {
  let watch = watch_copy()
  let steps = export_steps(watch, [stream()], True)
  use answer <- try(run_script(steps, read_rows(True, _)))
  use _rows <- try(map_error(answer, inspect))
  use bytes <- try(read_copy(watch))
  to_string(bytes) |> replace_error("Bad SQL encoding")
}

/// Capture the complete binary stream sent by COPY FROM.
pub fn write_rows() {
  let description =
    StatementDescription(parameters: [], columns: [
      new("id", 23),
      new("name", 25),
    ])
  let rows = [#(7, Some("Ada")), #(8, None)]
  capture_data(description, 2, run_copy_from(
    _,
    into: table("people"),
    columns: ["id", "name"],
    rows:,
    write: fields,
  ))
}

/// A server with a zero-column target accepts the zero-field tuple.
pub fn write_empty_row() {
  let description = StatementDescription(parameters: [], columns: [])
  capture_data(description, 0, run_copy_from(
    _,
    into: table("no_columns"),
    columns: [],
    rows: [Nil],
    write: empty_fields,
  ))
}

/// Read one CopyData message for each supplied chunk.
pub fn read_stream(
  chunks: List(BitArray),
  two_columns: Bool,
) -> Result(Result(List(List(Cell)), Reason), String) {
  let watch = watch_copy()
  let steps = export_steps(watch, chunks, two_columns)
  use result <- try(run_script(steps, read_rows(two_columns, _)))
  use _sql <- try(read_copy(watch))
  Ok(map_error(result, get_reason))
}

fn get_reason(error: Error(PostgresError)) {
  get_cause(error).reason
}

fn read_sql(reason) {
  case reason {
    InterceptorFailed(sql) -> Ok(sql)
    other -> Error(inspect(other))
  }
}

fn refuse_with_sql(request: Request, _next) {
  Error(InterceptorFailed(request.sql))
}

fn fields(person: #(Int, Option(String))) {
  [field(int, person.0), field(nullable(text), person.1)]
}

fn empty_fields(_row) {
  []
}

fn capture_data(description, count, run) {
  let watch = watch_copy()
  let ready = copy_start(71, count)
  let steps = [
    describe_statement(description),
    Import(watch, ready, completion_for(count)),
  ]
  use answer <- try(run_script(steps, run))
  use _count <- try(map_error(answer, inspect))
  read_copy(watch)
}

fn export_steps(watch, chunks, two_columns) {
  let columns = case two_columns {
    True -> [new("id", 17), new("name", 17)]
    False -> [new("value", 17)]
  }
  let description = StatementDescription(parameters: [], columns:)
  let start = copy_start(72, length(columns))
  let data = concat(map(chunks, copy_data))
  [
    describe_statement(description),
    Export(watch, <<start:bits, data:bits, "c", 4:32, { completed() }:bits>>),
  ]
}

fn copy_start(tag, count) {
  let formats = concat(repeat(<<1:16>>, count))
  <<
    "1",
    4:32,
    "2",
    4:32,
    tag,
    { 7 + byte_size(formats) }:32,
    1,
    count:16,
    formats:bits,
  >>
}

fn copy_data(bytes) {
  <<"d", { 4 + byte_size(bytes) }:32, bytes:bits>>
}

fn completion_for(columns) {
  case columns {
    0 -> <<"C", 11:32, "COPY 1", 0, "Z", 5:32, "I">>
    _ -> completed()
  }
}

fn completed() {
  <<"C", 11:32, "COPY 2", 0, "Z", 5:32, "I">>
}

fn read_rows(two_columns, pool) {
  run_copy_to(
    query("SELECT 1"),
    pool,
    read: cells(two_columns),
    from: [],
    with: collect,
  )
  |> result.map(reverse)
}

fn collect(rows, values) {
  [values, ..rows]
}

fn cells(two_columns) {
  use first <- column(bytea)
  case two_columns {
    True -> {
      use second <- column(nullable(bytea))
      row([Binary(first), cell(second)])
    }
    False -> row([Binary(first)])
  }
}

fn cell(value) {
  case value {
    Some(bytes) -> Binary(bytes)
    None -> Null
  }
}
