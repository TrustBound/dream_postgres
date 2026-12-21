//// Requests and answers for the tests of the normalizers, the keys and
//// the secrets, with cells written already as a recorder sees them.

import dream_postgres/codec.{
  type Codec, type Field, custom, field, int, nullable, text, uuid,
}
import dream_postgres/copy.{run_copy_from, run_copy_to}
import dream_postgres/error.{InterceptorFailed}
import dream_postgres/interceptor.{
  type Outcome, type Request, Request, SqlAnswer, Statement, StatementAnswer,
  column, copy_to_rows,
}
import dream_postgres/normalize.{apply_normalizer, create_uuid_normalizer}
import dream_postgres/pool.{add_connection_interceptor, stop_pool}
import dream_postgres/query.{add_secret_parameter, affected, parameter, query}
import dream_postgres/raw.{
  type Cell, type TypeDescription, Base, Binary, CommandResult, Null,
  StatementDescription, TypeDescription,
}
import dream_postgres/recorder.{create_sql_and_parameters_key, create_sql_key}
import dream_postgres/recording.{
  RecordedCopyFrom, RecordedEntry, Recording, WrittenRows,
}
import dream_postgres/row.{single}
import dream_postgres/table.{table}
import dream_uuid.{from_bit_array, to_bit_array}
import fixtures/codec_parameters.{create_parameter_recording}
import fixtures/column_description.{new}
import fixtures/interceptors.{answer_with}
import fixtures/no_database.{connection, start_matched_playback}
import fixtures/type_catalog.{base_with_id, int4}
import gleam/erlang/process.{new_subject, receive, send}
import gleam/function.{identity}
import gleam/list.{length, map}
import gleam/option.{None, Some}
import gleam/result.{map_error, replace_error, try}
import gleam/string.{inspect}
import gleam/time/timestamp.{system_time, to_unix_seconds_and_nanoseconds}

/// A UUID that a database could make.
pub const uuid_text = "0b8f5c2e-6a1d-4f3b-9c7e-2d4a6b8c0e1f"

/// The text of the first placeholder.
pub const first_placeholder = "deadbeef-dead-4eef-8ead-beef00000001"

/// The 16 bytes of `uuid_text`.
///
/// ## Example
///
/// ```gleam
/// Binary(normalize_inputs.uuid_bytes())
/// ```
pub fn uuid_bytes() -> BitArray {
  <<0x0b8f5c2e:32, 0x6a1d:16, 0x4f3b:16, 0x9c7e:16, 0x2d4a6b8c0e1f:48>>
}

/// The 16 bytes of the placeholder with this number, below 100.
///
/// ## Example
///
/// ```gleam
/// normalize_inputs.placeholder_bytes(1)
/// ```
pub fn placeholder_bytes(number: Int) -> BitArray {
  <<
    0xdeadbeef:32,
    0xdead:16,
    0x4eef:16,
    0x8ead:16,
    0xbeef:16,
    0:24,
    { number / 10 }:4,
    { number % 10 }:4,
  >>
}

/// The type of this name in `pg_catalog`, with the id 1.
///
/// ## Example
///
/// ```gleam
/// normalize_inputs.type_named("uuid")
/// ```
pub fn type_named(name: String) -> TypeDescription {
  TypeDescription(id: 1, schema: "pg_catalog", name:, kind: Base)
}

/// The answer of a statement with one column of the type, and the rows.
///
/// ## Example
///
/// ```gleam
/// normalize_inputs.rows_of("uuid", [[Binary(normalize_inputs.uuid_bytes())]])
/// ```
pub fn rows_of(type_name: String, rows: List(List(Cell))) -> Outcome {
  Ok(StatementAnswer(
    description: StatementDescription(parameters: [], columns: [
      new("value", 1),
    ]),
    types: [type_named(type_name)],
    result: CommandResult(rows:, tag: "SELECT", count: length(rows)),
  ))
}

/// The answer of a `run_sql` call with the rows, whose cells have no type.
///
/// ## Example
///
/// ```gleam
/// normalize_inputs.sql_rows([[Text(<<"1":utf8>>)]])
/// ```
pub fn sql_rows(rows: List(List(Cell))) -> Outcome {
  Ok(
    SqlAnswer(results: [
      CommandResult(rows:, tag: "SELECT", count: length(rows)),
    ]),
  )
}

/// Read the bytes of the normalized UUID with a COPY reader.
pub fn read_normalized_uuid() -> Result(List(List(Cell)), String) {
  use value <- try(from_bit_array(uuid_bytes()) |> map_error(inspect))
  let outcome = copy_to_rows([column("value", "uuid")], [[field(uuid, value)]])
  let normalized =
    apply_normalizer(
      statement("SELECT 1", []),
      create_uuid_normalizer(keep: []),
      answering(outcome),
    )
  let database = connection()
  let source =
    add_connection_interceptor(database, using: answer_with(normalized))
  let result =
    run_copy_to(
      query("SELECT 1"),
      source,
      read: single(uuid),
      from: [],
      with: collect_uuid,
    )
  stop_pool(database)
  map_error(result, inspect)
}

/// Capture the public request after playback encodes the parameter.
pub fn write_statement(
  subject,
  description: TypeDescription,
) -> Result(Request, String) {
  let recording = create_parameter_recording("SELECT $1", [description])
  capture_request(recording, affected(subject, _))
}

/// Write PostgreSQL text format instead of the standard binary string.
pub fn write_text() -> Result(Request, String) {
  let writer =
    custom(type_name: "text", to_text: identity, from_text: Ok, placeholder: "")
  write_statement(
    query("SELECT $1") |> parameter(writer, "ab"),
    base_with_id(25, "text"),
  )
}

/// Keep the secret marker supplied by the query builder.
pub fn write_secret() -> Result(Request, String) {
  write_statement(
    query("SELECT $1") |> add_secret_parameter(text, "hunter2"),
    base_with_id(25, "text"),
  )
}

/// Normalize a mix of unwritten and secret parameters.
pub fn normalize_secret() -> Result(Outcome, String) {
  use secret <- result.map(write_secret())
  normalize_request(
    statement("SELECT $1, $2", [field(int, 1), ..secret.parameters]),
  )
}

/// Normalize the request at the point where the recorder sees it.
pub fn normalize_request(request: Request) -> Outcome {
  apply_normalizer(request, create_uuid_normalizer(keep: []), refusing_with_key)
}

/// Capture a UUID after serialization as a query parameter.
pub fn write_uuid() -> Result(Request, String) {
  use value <- try(from_bit_array(uuid_bytes()) |> map_error(inspect))
  write_statement(
    query("SELECT $1") |> parameter(uuid, value),
    base_with_id(2950, "uuid"),
  )
}

/// Capture a UUID after serialization as a field in a COPY row.
pub fn write_uuid_copy() -> Result(Request, String) {
  use value <- try(from_bit_array(uuid_bytes()) |> map_error(inspect))
  write_rows([value], uuid, base_with_id(2950, "uuid"))
}

/// Capture nullable integers using the COPY FROM writer.
pub fn write_numbers(numbers) -> Result(Request, String) {
  write_rows(numbers, nullable(int), int4())
}

/// A statement with the SQL and the parameters.
///
/// ## Example
///
/// ```gleam
/// normalize_inputs.statement("SELECT $1", [field(int, 1)])
/// ```
pub fn statement(sql: String, parameters: List(Field)) -> Request {
  Request(sql:, name: None, parameters:, kind: Statement)
}

/// The end of a chain that gives the outcome.
///
/// ## Example
///
/// ```gleam
/// interceptor(request, normalize_inputs.answering(outcome))
/// ```
pub fn answering(outcome: Outcome) -> fn(Request) -> Outcome {
  fn(_request) { outcome }
}

/// The end of a chain that refuses with the key of the request that
/// reached it, so a test sees what the interceptor passed on.
///
/// ## Example
///
/// ```gleam
/// interceptor(request, normalize_inputs.refusing_with_key)
/// ```
pub fn refusing_with_key(request: Request) -> Outcome {
  Error(InterceptorFailed(reason: create_sql_and_parameters_key(request)))
}

/// A binary `timestamptz` cell of now.
///
/// ## Example
///
/// ```gleam
/// normalize_inputs.now_cell()
/// ```
pub fn now_cell() -> Cell {
  let #(seconds, nanoseconds) = to_unix_seconds_and_nanoseconds(system_time())
  let microseconds = { seconds - 946_684_800 } * 1_000_000 + nanoseconds / 1000
  Binary(<<microseconds:64>>)
}

/// The cell of 2024-01-01 00:00:00 UTC that replaces a timestamp near now.
///
/// ## Example
///
/// ```gleam
/// normalize_inputs.fixed_timestamp_cell()
/// ```
pub fn fixed_timestamp_cell() -> Cell {
  Binary(<<757_382_400_000_000:64>>)
}

fn write_rows(values: List(a), writer: Codec(a), description: TypeDescription) {
  let sql = "COPY \"items\" (\"value\") FROM STDIN (FORMAT binary)"
  let stored = WrittenRows(types: [description], rows: map(values, empty_row))
  let request =
    RecordedCopyFrom(
      sql:,
      rows: Some(stored),
      types: [description],
      outcome: Ok(length(values)),
    )
  let recording =
    Recording(entries: [RecordedEntry(key: "copy_from\n" <> sql, request:)])
  capture_request(
    recording,
    run_copy_from(
      _,
      into: table("items"),
      columns: ["value"],
      rows: values,
      write: one_field(writer, _),
    ),
  )
}

fn empty_row(_value) {
  [Null]
}

fn one_field(writer, value) {
  [field(writer, value)]
}

fn capture_request(recording, run) {
  let seen = new_subject()
  use database <- try(start_matched_playback(recording, capture_key(_, seen)))
  let result = run(database)
  stop_pool(database)
  use _count <- try(map_error(result, inspect))
  receive(seen, 1000) |> replace_error("Recorder did not receive the request")
}

fn capture_key(request, seen) {
  send(seen, request)
  create_sql_key(request)
}

fn collect_uuid(rows, value) {
  [[Binary(to_bit_array(value))], ..rows]
}
