//// Interceptors for `recorder.intercept` that make the values that
//// change in each run the same in each recording: random UUIDs and
//// timestamps of now. Two record runs of the same test then write the
//// same bytes.
////
//// They change the cells that are written already: the parameters and
//// the rows of the copy that a recorder keeps, the rows of each answer,
//// and the SQL text. Each recording gets its own state: a recorder runs
//// its interceptors in its own process, and a new recorder starts with no
//// UUID known.
////
//// ### Start the recorder of one test <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/start_api_key_recorder.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
////
//// ```gleam
//// import dream_errors.{type Error}
//// import dream_postgres/error.{type PostgresError}
//// import dream_postgres/normalize.{
////   apply_normalizer, create_timestamp_normalizer, create_uuid_normalizer,
//// }
//// import dream_postgres/recorder.{
////   type Mode, type Recorder, create_sql_and_parameters_key, intercept, match_on,
////   mode, recorder, start_recorder,
//// }
////
//// /// Starts the recorder of the test that creates an API key. The test
//// /// gives the mode, which it reads from its own config.
//// pub fn start_api_key_recorder(
////   recorder_mode: Mode,
//// ) -> Result(Recorder, Error(PostgresError)) {
////   let ids = create_uuid_normalizer(keep: [])
////   let times = create_timestamp_normalizer(window_days: 400)
////   recorder(file: "test/recordings/api_key_create.json")
////   |> mode(recorder_mode)
////   |> match_on(create_sql_and_parameters_key)
////   |> intercept(fn(request, next) { apply_normalizer(request, ids, next) })
////   |> intercept(fn(request, next) { apply_normalizer(request, times, next) })
////   |> start_recorder
//// }
//// ```

import dream_postgres/codec.{type Field, field_to_hidden, hidden_to_field}
import dream_postgres/interceptor.{
  type Answer, type Outcome, type Request, type RequestKind, CopyFrom,
  CopyFromAnswer, CopyTo, CopyToAnswer, Request, Sql, SqlAnswer, Statement,
  StatementAnswer, copy_rows_to_hidden, hidden_to_copy_rows, hidden_to_row_feed,
  row_feed_to_hidden,
}
import dream_postgres/internal/copy/request
import dream_postgres/internal/query/definition.{apply_cell_change}
import dream_postgres/raw.{
  type Cell, type ColumnDescription, type CommandResult,
  type StatementDescription, type TypeDescription, Binary, CommandResult, Null,
  Text,
}
import dream_uuid.{InvalidCharacter, MissingUrnPrefix, WrongLength}
import gleam/bit_array.{base16_encode}
import gleam/dict.{type Dict, get, insert}
import gleam/erlang/reference.{type Reference}
import gleam/int.{absolute_value, max, parse}
import gleam/list.{contains, drop, find, index_map, reverse}
import gleam/option.{type Option, Some, flatten, from_result, unwrap}
import gleam/result
import gleam/string.{
  concat, drop_start, lowercase, pad_start, pop_grapheme, slice, starts_with,
}
import gleam/time/timestamp.{system_time, to_unix_seconds_and_nanoseconds}

/// The first 28 characters of each UUID placeholder.
const placeholder_prefix = "deadbeef-dead-4eef-8ead-beef"

/// The microseconds from 1970-01-01 to 2000-01-01, where the timestamps
/// of PostgreSQL count from.
const postgres_epoch_microseconds = 946_684_800_000_000

/// The timestamp that replaces each timestamp near now:
/// 2024-01-01 00:00:00 UTC, in microseconds from 2000-01-01.
const fixed_timestamp_microseconds = 757_382_400_000_000

const microseconds_in_a_day = 86_400_000_000

/// The types whose binary cells hold UTF-8 text.
const text_types = ["text", "varchar", "bpchar", "name", "json", "xml"]

// --- UUIDs --------------------------------------------------------------------------

/// The UUIDs that a UUID normalizer knows, with the number
/// of the placeholder of each, and the number of the next placeholder.
type UuidMap {
  UuidMap(numbers: Dict(String, Int), next_number: Int)
}

/// What a UUID normalizer does with one UUID.
type UuidChange {
  /// A UUID of `keep`: it stays as it was.
  Kept
  /// The UUID becomes the placeholder with this number.
  Placeholder(number: Int)
}

/// A normalization policy. Reuse one value across the requests and
/// responses of a recording so repeated UUIDs keep the same placeholders.
pub opaque type Normalizer {
  UuidNormalizer(key: Reference, kept: List(String))
  TimestampNormalizer(window: Int)
}

/// A policy that replaces each random UUID with a placeholder:
/// `deadbeef-dead-4eef-8ead-beef00000001` for the first UUID it sees,
/// `...00000002` for the second, and so on. The same UUID gets the same
/// placeholder each time, as 16 bytes of a `uuid` cell and as text in a
/// text cell, in JSON or in SQL. The UUIDs of `keep`, such as the UUIDs
/// of seed data, do not change. A placeholder does not change, so a
/// placeholder that playback gives the app can go back in a parameter.
///
/// ### Start the recorder of one test <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/start_api_key_recorder.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/normalize.{
///   apply_normalizer, create_timestamp_normalizer, create_uuid_normalizer,
/// }
/// import dream_postgres/recorder.{
///   type Mode, type Recorder, create_sql_and_parameters_key, intercept, match_on,
///   mode, recorder, start_recorder,
/// }
///
/// /// Starts the recorder of the test that creates an API key. The test
/// /// gives the mode, which it reads from its own config.
/// pub fn start_api_key_recorder(
///   recorder_mode: Mode,
/// ) -> Result(Recorder, Error(PostgresError)) {
///   let ids = create_uuid_normalizer(keep: [])
///   let times = create_timestamp_normalizer(window_days: 400)
///   recorder(file: "test/recordings/api_key_create.json")
///   |> mode(recorder_mode)
///   |> match_on(create_sql_and_parameters_key)
///   |> intercept(fn(request, next) { apply_normalizer(request, ids, next) })
///   |> intercept(fn(request, next) { apply_normalizer(request, times, next) })
///   |> start_recorder
/// }
/// ```
pub fn create_uuid_normalizer(keep keep: List(String)) -> Normalizer {
  UuidNormalizer(reference.new(), list.map(keep, lowercase))
}

/// A policy that replaces each `timestamp` and `timestamptz` cell
/// within `window_days` days of now with 2024-01-01 00:00:00 UTC.
///
/// ### Start the recorder of one test <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/start_api_key_recorder.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/normalize.{
///   apply_normalizer, create_timestamp_normalizer, create_uuid_normalizer,
/// }
/// import dream_postgres/recorder.{
///   type Mode, type Recorder, create_sql_and_parameters_key, intercept, match_on,
///   mode, recorder, start_recorder,
/// }
///
/// /// Starts the recorder of the test that creates an API key. The test
/// /// gives the mode, which it reads from its own config.
/// pub fn start_api_key_recorder(
///   recorder_mode: Mode,
/// ) -> Result(Recorder, Error(PostgresError)) {
///   let ids = create_uuid_normalizer(keep: [])
///   let times = create_timestamp_normalizer(window_days: 400)
///   recorder(file: "test/recordings/api_key_create.json")
///   |> mode(recorder_mode)
///   |> match_on(create_sql_and_parameters_key)
///   |> intercept(fn(request, next) { apply_normalizer(request, ids, next) })
///   |> intercept(fn(request, next) { apply_normalizer(request, times, next) })
///   |> start_recorder
/// }
/// ```
pub fn create_timestamp_normalizer(window_days window_days: Int) -> Normalizer {
  TimestampNormalizer(window_days * microseconds_in_a_day)
}

/// Apply the policy to the request, pass it to the rest of the chain
/// once and apply the same policy to its answer. An error passes through
/// unchanged. Use this function in a recorder or a connection interceptor.
///
/// ### Start the recorder of one test <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/start_api_key_recorder.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/normalize.{
///   apply_normalizer, create_timestamp_normalizer, create_uuid_normalizer,
/// }
/// import dream_postgres/recorder.{
///   type Mode, type Recorder, create_sql_and_parameters_key, intercept, match_on,
///   mode, recorder, start_recorder,
/// }
///
/// /// Starts the recorder of the test that creates an API key. The test
/// /// gives the mode, which it reads from its own config.
/// pub fn start_api_key_recorder(
///   recorder_mode: Mode,
/// ) -> Result(Recorder, Error(PostgresError)) {
///   let ids = create_uuid_normalizer(keep: [])
///   let times = create_timestamp_normalizer(window_days: 400)
///   recorder(file: "test/recordings/api_key_create.json")
///   |> mode(recorder_mode)
///   |> match_on(create_sql_and_parameters_key)
///   |> intercept(fn(request, next) { apply_normalizer(request, ids, next) })
///   |> intercept(fn(request, next) { apply_normalizer(request, times, next) })
///   |> start_recorder
/// }
/// ```
pub fn apply_normalizer(
  request: Request,
  policy: Normalizer,
  next: fn(Request) -> Outcome,
) -> Outcome {
  let changed =
    Request(
      ..request,
      sql: apply_sql_policy(request.sql, policy),
      parameters: list.map(request.parameters, apply_parameter_change(_, policy)),
      kind: changed_kind(request, policy),
    )
  next(changed) |> result.map(changed_answer(_, policy))
}

fn apply_sql_policy(text: String, policy: Normalizer) -> String {
  case policy {
    UuidNormalizer(key, kept) ->
      apply_uuid_replacements(text, uuid_change(key, kept, _))
    TimestampNormalizer(_) -> text
  }
}

fn apply_cell_policy(
  type_description: Option(TypeDescription),
  cell: Cell,
  policy: Normalizer,
) -> Cell {
  case policy {
    UuidNormalizer(key, kept) ->
      apply_uuid_cell(
        type_description,
        cell,
        uuid_change(key, kept, _),
        apply_sql_policy(_, policy),
      )
    TimestampNormalizer(window) ->
      apply_timestamp_cell(type_description, cell, window)
  }
}

fn apply_typed_policy(
  description: TypeDescription,
  cell: Cell,
  policy: Normalizer,
) -> Cell {
  apply_cell_policy(Some(description), cell, policy)
}

fn apply_field_policy(value, policy: Normalizer) {
  apply_cell_change(value, fn(description, cell) {
    apply_typed_policy(description, cell, policy)
  })
}

fn apply_copy_policy(values, policy: Normalizer) {
  list.map(values, apply_field_policy(_, policy))
}

fn changed_kind(request: Request, policy: Normalizer) -> RequestKind {
  case request.kind {
    CopyFrom(table:, columns:, rows:) ->
      CopyFrom(
        table:,
        columns:,
        rows: hidden_to_row_feed(
          request.get_map_rows(
            row_feed_to_hidden(rows),
            fn(_row_number, values) { apply_copy_policy(values, policy) },
          ),
        ),
      )
    Statement | Sql | CopyTo -> request.kind
  }
}

fn changed_answer(answer: Answer, policy: Normalizer) -> Answer {
  case answer {
    StatementAnswer(description:, types:, result:) ->
      StatementAnswer(
        description:,
        types:,
        result: CommandResult(
          ..result,
          rows: apply_row_changes(
            result.rows,
            get_column_types(description, types),
            policy,
          ),
        ),
      )
    SqlAnswer(results:) ->
      SqlAnswer(results: list.map(results, apply_result_changes(_, policy)))
    CopyFromAnswer(..) -> answer
    CopyToAnswer(description:, types:, rows:) ->
      CopyToAnswer(
        description:,
        types:,
        rows: hidden_to_copy_rows(
          request.get_change_recorded_rows(
            copy_rows_to_hidden(rows),
            apply_row_changes(_, get_column_types(description, types), policy),
          ),
        ),
      )
  }
}

// The type of each column of the answer.
fn get_column_types(
  description: StatementDescription(String),
  types: List(TypeDescription),
) -> List(Option(TypeDescription)) {
  list.map(description.columns, get_column_type(_, types))
}

fn apply_row_changes(
  rows: List(List(Cell)),
  types: List(Option(TypeDescription)),
  policy: Normalizer,
) -> List(List(Cell)) {
  list.map(rows, fn(row) {
    index_map(row, fn(row_cell, position) {
      apply_row_change(row_cell, position, types, policy)
    })
  })
}

fn get_type_at(
  types: List(Option(TypeDescription)),
  position: Int,
) -> Option(TypeDescription) {
  types
  |> drop(position)
  |> list.first
  |> from_result
  |> flatten
}

// The cell with each UUID in it replaced: the bytes of a `uuid` cell, and
// the text of a text cell.
fn apply_uuid_cell(
  type_description: Option(TypeDescription),
  cell: Cell,
  change_uuid: fn(String) -> UuidChange,
  change_text: fn(String) -> String,
) -> Cell {
  case get_type_name(type_description), cell {
    "uuid", Binary(<<_:bytes-size(16)>> as bytes) ->
      Binary(apply_uuid_byte_change(bytes, change_uuid(serialize_uuid(bytes))))
    "jsonb", Binary(<<1, json:bytes>>) ->
      Binary(<<1, apply_text_changes(json, change_text):bits>>)
    name, Binary(bytes) -> apply_text_type_cell(name, bytes, change_text)
    _, Text(bytes) -> Text(apply_text_changes(bytes, change_text))
    _, Null -> Null
  }
}

fn apply_text_type_cell(
  name: String,
  bytes: BitArray,
  change_text: fn(String) -> String,
) -> Cell {
  case contains(text_types, name) {
    True -> Binary(apply_text_changes(bytes, change_text))
    False -> Binary(bytes)
  }
}

fn get_type_name(type_description: Option(TypeDescription)) -> String {
  type_description
  |> option.map(get_description_name)
  |> unwrap("")
}

// Bytes that are not UTF-8 hold no text, so they do not change.
fn apply_text_changes(
  bytes: BitArray,
  change_text: fn(String) -> String,
) -> BitArray {
  bit_array.to_string(bytes)
  |> result.map(apply_utf8_change(_, change_text))
  |> result.unwrap(bytes)
}

// The text with each UUID in the canonical text form replaced.
fn apply_uuid_replacements(
  text: String,
  change_uuid: fn(String) -> UuidChange,
) -> String {
  apply_uuid_replacements_from(text, change_uuid, [])
}

fn apply_uuid_replacements_from(
  text: String,
  change_uuid: fn(String) -> UuidChange,
  done: List(String),
) -> String {
  let candidate = slice(text, 0, 36)
  apply_uuid_candidate(candidate, text, change_uuid, done)
}

fn apply_uuid_text_change(uuid_text: String, change: UuidChange) -> String {
  case change {
    Kept -> uuid_text
    Placeholder(number:) ->
      placeholder_prefix <> pad_start(int.to_string(number), 8, "0")
  }
}

// The 16 bytes of the placeholder are the bytes of its text: the digits
// of the number are its last eight hex digits.
fn apply_uuid_byte_change(bytes: BitArray, change: UuidChange) -> BitArray {
  case change {
    Kept -> bytes
    Placeholder(number:) -> <<
      0xdeadbeef:32,
      0xdead:16,
      0x4eef:16,
      0x8ead:16,
      0xbeef:16,
      count_decimal_digits(number, 8, <<>>):bits,
    >>
  }
}

// The last `count` decimal digits of the number, 4 bits each.
fn count_decimal_digits(number: Int, count: Int, done: BitArray) -> BitArray {
  case count > 0 {
    True ->
      count_decimal_digits(number / 10, count - 1, <<
        { number % 10 }:4,
        done:bits,
      >>)
    False -> done
  }
}

// What the interceptor does with a UUID, from its text. The map of the
// UUIDs is kept in the process that runs the interceptor.
fn uuid_change(
  map_key: Reference,
  kept: List(String),
  uuid_text: String,
) -> UuidChange {
  let canonical = lowercase(uuid_text)
  case contains(kept, canonical) {
    True -> Kept
    False -> {
      let #(number, uuid_map) =
        get_placeholder_number(stored_map(map_key), canonical)
      store_map(map_key, uuid_map)
      Placeholder(number:)
    }
  }
}

fn stored_map(map_key: Reference) -> UuidMap {
  stored(map_key) |> unwrap(UuidMap(numbers: dict.new(), next_number: 1))
}

// The number of the placeholder of the UUID. A placeholder keeps its own
// number, and the next new UUID gets a number after it.
fn get_placeholder_number(
  uuid_map: UuidMap,
  canonical: String,
) -> #(Int, UuidMap) {
  case get(uuid_map.numbers, canonical), get_own_number(canonical) {
    Ok(number), _ -> #(number, uuid_map)
    Error(Nil), Ok(number) -> #(
      number,
      UuidMap(
        numbers: insert(uuid_map.numbers, canonical, number),
        next_number: max(uuid_map.next_number, number + 1),
      ),
    )
    Error(Nil), Error(Nil) -> #(
      uuid_map.next_number,
      UuidMap(
        numbers: insert(uuid_map.numbers, canonical, uuid_map.next_number),
        next_number: uuid_map.next_number + 1,
      ),
    )
  }
}

// The number of a placeholder, or an error for any other UUID.
fn get_own_number(canonical: String) -> Result(Int, Nil) {
  case starts_with(canonical, placeholder_prefix) {
    True -> parse(drop_start(canonical, 28))
    False -> Error(Nil)
  }
}

// The canonical text of the 16 bytes of a UUID.
fn serialize_uuid(bytes: BitArray) -> String {
  let hex = lowercase(base16_encode(bytes))
  slice(hex, 0, 8)
  <> "-"
  <> slice(hex, 8, 4)
  <> "-"
  <> slice(hex, 12, 4)
  <> "-"
  <> slice(hex, 16, 4)
  <> "-"
  <> slice(hex, 20, 12)
}

@external(erlang, "dream_postgres_normalize_ffi", "stored")
fn stored(map_key: Reference) -> Option(UuidMap)

@external(erlang, "dream_postgres_normalize_ffi", "store")
fn store_map(map_key: Reference, uuid_map: UuidMap) -> Nil

// --- Timestamps ---------------------------------------------------------------------

fn apply_timestamp_cell(
  type_description: Option(TypeDescription),
  cell: Cell,
  window: Int,
) -> Cell {
  case get_type_name(type_description), cell {
    "timestamp", Binary(<<microseconds:signed-size(64)>>)
    | "timestamptz", Binary(<<microseconds:signed-size(64)>>)
    -> apply_near_now_cell(microseconds, window)
    _, Binary(..) | _, Text(..) | _, Null -> cell
  }
}

fn apply_near_now_cell(microseconds: Int, window: Int) -> Cell {
  case absolute_value(microseconds - now_microseconds()) <= window {
    True -> Binary(<<fixed_timestamp_microseconds:size(64)>>)
    False -> Binary(<<microseconds:size(64)>>)
  }
}

// Now, in microseconds from 2000-01-01.
fn now_microseconds() -> Int {
  let #(seconds, nanoseconds) = to_unix_seconds_and_nanoseconds(system_time())
  seconds * 1_000_000 + nanoseconds / 1000 - postgres_epoch_microseconds
}

/// The parameter with each cell changed.
fn apply_parameter_change(parameter: Field, policy: Normalizer) -> Field {
  parameter
  |> field_to_hidden
  |> apply_field_policy(policy)
  |> hidden_to_field
}

fn apply_result_changes(sql_result: CommandResult, policy) {
  CommandResult(
    ..sql_result,
    rows: apply_row_changes(sql_result.rows, [], policy),
  )
}

fn has_column_type(
  type_description: TypeDescription,
  answer_column: ColumnDescription(String),
) -> Bool {
  type_description.id == answer_column.type_id
}

fn get_column_type(answer_column, types) {
  find(types, has_column_type(_, answer_column))
  |> from_result
}

fn apply_row_change(row_cell, position, types, policy) {
  apply_cell_policy(get_type_at(types, position), row_cell, policy)
}

fn get_description_name(described: TypeDescription) {
  described.name
}

fn apply_utf8_change(text, change_text) {
  bit_array.from_string(change_text(text))
}

fn apply_uuid_candidate(
  candidate: String,
  text: String,
  change_uuid: fn(String) -> UuidChange,
  done: List(String),
) {
  case dream_uuid.from_string(candidate), pop_grapheme(text) {
    Ok(_uuid), _ ->
      apply_uuid_replacements_from(drop_start(text, 36), change_uuid, [
        apply_uuid_text_change(candidate, change_uuid(candidate)),
        ..done
      ])
    Error(WrongLength(..)), Ok(#(first, rest))
    | Error(InvalidCharacter(..)), Ok(#(first, rest))
    | Error(MissingUrnPrefix), Ok(#(first, rest))
    -> apply_uuid_replacements_from(rest, change_uuid, [first, ..done])
    Error(WrongLength(..)), Error(Nil)
    | Error(InvalidCharacter(..)), Error(Nil)
    | Error(MissingUrnPrefix), Error(Nil)
    -> concat(reverse(done))
  }
}
