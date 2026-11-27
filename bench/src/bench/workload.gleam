//// The workload: the steps that both stacks replay, and its file.
////
//// The file is JSON lines. The first line is the header. Each other line
//// is one session: the steps of one fixture file, in order.
////
//// ```json
//// {"format":"dream_postgres_bench_workload","version":1,"method":"generated","seed":831,"fixture_directory":"..."}
//// {"fixture":"admin_alerts_list_ok.json","steps":[{"kind":"run","sql":"...","parameters":[...],"expectation":{"kind":"rows","count":1}}]}
//// ```
////
//// The format does not depend on how the values were made. The header
//// names the method, and each parameter names the source of its value: a
//// generated value, a value reused from an earlier row of the same
//// session, or a recorded value. A later maker with recorded values
//// writes the same format, so the runners stay as they are.

import bench/parameter_type.{
  type ParameterType, ArrayType, EnumType, TextType, scalar_type_of_name,
  type_name,
}
import gleam/bit_array.{base16_decode, base16_encode}
import gleam/dynamic/decode.{
  type Decoder, bool, failure, field, float, int, list, map, one_of, recursive,
  string, success,
}
import gleam/int.{to_float}
import gleam/json.{
  type DecodeError, type Json, object, parse, preprocessed_array,
}
import gleam/list.{filter, index_map, map as map_list, try_map}
import gleam/result.{map as map_ok, map_error, try}
import gleam/string.{join, split, trim}
import simplifile.{type FileError, read, write}

/// The version of the file format that this module reads and writes.
pub const format_version = 1

const format_name = "dream_postgres_bench_workload"

/// One typed value of a parameter.
pub type WorkloadValue {
  NullValue
  BooleanValue(value: Bool)
  IntegerValue(value: Int)
  FloatValue(value: Float)
  /// Text, and the text forms of `json`, `jsonb`, `inet` and enum labels.
  TextValue(value: String)
  /// The bytes of a `bytea`, or the 16 bytes of a `uuid`.
  BytesValue(value: BitArray)
  DateValue(days_since_epoch: Int)
  TimeValue(microseconds_since_midnight: Int)
  /// A `timestamp` or `timestamptz`, in UTC.
  TimestampValue(microseconds_since_epoch: Int)
  ArrayValue(elements: List(WorkloadValue))
}

/// Where the value of a parameter comes from.
pub type ValueSource {
  /// Made from the seed of the header.
  Generated
  /// A value of an earlier row of the same session: the step's index in
  /// the session, then the row and the column, all from 0. A runner uses
  /// the value that this row has in its own replay, and the stored value
  /// when its replay has no such row.
  Reused(step: Int, row: Int, column: Int)
  /// A value that the recording stored. The generated method never writes
  /// it.
  Recorded
}

/// One parameter of a step.
pub type Parameter {
  Parameter(
    parameter_type: ParameterType,
    value: WorkloadValue,
    source: ValueSource,
  )
}

/// What the recording says the step gave.
pub type Expectation {
  /// The step worked, with this row count.
  ExpectRows(count: Int)
  /// The step failed.
  ExpectFailure
}

/// Why a step is not replayed.
pub type SkipReason {
  /// The server refused to prepare the statement.
  StatementRefused(code: String, message: String)
  /// A parameter has a type that the workload cannot fill.
  UnsupportedType(type_name: String)
  /// The statement could not be described, for a reason other than the
  /// server's refusal.
  DescribeFailed(detail: String)
  /// The maker had no description of the statement.
  StatementNotDescribed
}

/// One step of a session.
pub type Step {
  /// A statement to run with its parameters.
  RunStep(sql: String, parameters: List(Parameter), expectation: Expectation)
  /// A reset between tests, such as `TRUNCATE`. The runners do not replay
  /// it: each session runs in a transaction that is rolled back.
  ResetStep(sql: String)
  /// A statement that is not replayed.
  SkippedStep(sql: String, reason: SkipReason)
}

/// The steps of one fixture file.
pub type Session {
  Session(fixture: String, steps: List(Step))
}

/// The first line of the file.
pub type Header {
  Header(
    format_version: Int,
    /// How the values were made, for example `generated`.
    method: String,
    /// The seed of the generated values.
    seed: Int,
    fixture_directory: String,
  )
}

/// A whole workload.
pub type Workload {
  Workload(header: Header, sessions: List(Session))
}

/// Why a workload file could not be read or written.
pub type WorkloadError {
  WorkloadUnreadable(path: String, error: FileError)
  WorkloadUnwritable(path: String, error: FileError)
  WorkloadEmpty
  HeaderUndecodable(error: DecodeError)
  UnknownFormatVersion(version: Int)
  /// The line, counted from 1, is not a session.
  SessionUndecodable(line: Int, error: DecodeError)
}

// The file --------------------------------------------------------------------

/// Writes a workload to a file.
///
/// ## Parameters
///
/// - `workload`: the workload
/// - `path`: the file
///
/// ## Returns
///
/// - `Ok(Nil)`: the file holds the workload
/// - `Error(WorkloadUnwritable)`: the file could not be written
pub fn write_workload(
  workload: Workload,
  path: String,
) -> Result(Nil, WorkloadError) {
  write(to: path, contents: workload_to_text(workload))
  |> map_error(WorkloadUnwritable(path, _))
}

/// Reads a workload from a file.
///
/// ## Parameters
///
/// - `path`: the file
///
/// ## Returns
///
/// - `Ok(Workload)`: the workload
/// - `Error(WorkloadError)`: the file could not be read or is not a
///   workload
pub fn read_workload(path: String) -> Result(Workload, WorkloadError) {
  use text <- try(read(path) |> map_error(WorkloadUnreadable(path, _)))
  workload_from_text(text)
}

/// The text of a workload file.
///
/// ## Parameters
///
/// - `workload`: the workload
///
/// ## Returns
///
/// The JSON lines: the header, then one line for each session.
pub fn workload_to_text(workload: Workload) -> String {
  let header_line = json.to_string(header_to_json(workload.header))
  let session_lines =
    map_list(workload.sessions, fn(session) {
      json.to_string(session_to_json(session))
    })
  join([header_line, ..session_lines], "\n") <> "\n"
}

/// Reads the text of a workload file.
///
/// ## Parameters
///
/// - `text`: the JSON lines
///
/// ## Returns
///
/// - `Ok(Workload)`: the workload
/// - `Error(WorkloadError)`: the text is not a workload of this format
///   version
pub fn workload_from_text(text: String) -> Result(Workload, WorkloadError) {
  let lines = text |> split("\n") |> filter(fn(line) { trim(line) != "" })
  case lines {
    [] -> Error(WorkloadEmpty)
    [header_line, ..session_lines] -> {
      use header <- try(
        parse(header_line, header_decoder()) |> map_error(HeaderUndecodable),
      )
      use Nil <- try(check_format_version(header))
      use sessions <- map_ok(
        session_lines
        |> index_map(fn(line, index) { #(index + 2, line) })
        |> try_map(parse_session_line),
      )
      Workload(header:, sessions:)
    }
  }
}

fn check_format_version(header: Header) -> Result(Nil, WorkloadError) {
  case header.format_version == format_version {
    True -> Ok(Nil)
    False -> Error(UnknownFormatVersion(header.format_version))
  }
}

fn parse_session_line(
  numbered_line: #(Int, String),
) -> Result(Session, WorkloadError) {
  let #(line_number, line) = numbered_line
  parse(line, session_decoder())
  |> map_error(SessionUndecodable(line_number, _))
}

// Encoding --------------------------------------------------------------------

fn header_to_json(header: Header) -> Json {
  object([
    #("format", json.string(format_name)),
    #("version", json.int(header.format_version)),
    #("method", json.string(header.method)),
    #("seed", json.int(header.seed)),
    #("fixture_directory", json.string(header.fixture_directory)),
  ])
}

fn session_to_json(session: Session) -> Json {
  object([
    #("fixture", json.string(session.fixture)),
    #("steps", json.array(session.steps, step_to_json)),
  ])
}

fn step_to_json(step: Step) -> Json {
  case step {
    RunStep(sql:, parameters:, expectation:) ->
      object([
        #("kind", json.string("run")),
        #("sql", json.string(sql)),
        #("parameters", json.array(parameters, parameter_to_json)),
        #("expectation", expectation_to_json(expectation)),
      ])
    ResetStep(sql:) ->
      object([#("kind", json.string("reset")), #("sql", json.string(sql))])
    SkippedStep(sql:, reason:) ->
      object([
        #("kind", json.string("skip")),
        #("sql", json.string(sql)),
        #("reason", skip_reason_to_json(reason)),
      ])
  }
}

fn expectation_to_json(expectation: Expectation) -> Json {
  case expectation {
    ExpectRows(count:) ->
      object([#("kind", json.string("rows")), #("count", json.int(count))])
    ExpectFailure -> object([#("kind", json.string("failure"))])
  }
}

fn skip_reason_to_json(reason: SkipReason) -> Json {
  case reason {
    StatementRefused(code:, message:) ->
      object([
        #("kind", json.string("statement_refused")),
        #("code", json.string(code)),
        #("message", json.string(message)),
      ])
    UnsupportedType(type_name:) ->
      object([
        #("kind", json.string("unsupported_type")),
        #("type_name", json.string(type_name)),
      ])
    DescribeFailed(detail:) ->
      object([
        #("kind", json.string("describe_failed")),
        #("detail", json.string(detail)),
      ])
    StatementNotDescribed ->
      object([#("kind", json.string("statement_not_described"))])
  }
}

fn parameter_to_json(parameter: Parameter) -> Json {
  object([
    #("type", parameter_type_to_json(parameter.parameter_type)),
    #("value", value_to_json(parameter.value)),
    #("source", source_to_json(parameter.source)),
  ])
}

/// The JSON of a parameter type: its name, and the labels of an enum or
/// the element type of an array.
///
/// ## Parameters
///
/// - `parameter_type`: the type
///
/// ## Returns
///
/// The JSON object.
pub fn parameter_type_to_json(parameter_type: ParameterType) -> Json {
  case parameter_type {
    EnumType(name:, first_label:, other_labels:) ->
      object([
        #("name", json.string("enum")),
        #("enum_name", json.string(name)),
        #("labels", json.array([first_label, ..other_labels], json.string)),
      ])
    ArrayType(element:) ->
      object([
        #("name", json.string("array")),
        #("element", parameter_type_to_json(element)),
      ])
    _scalar -> object([#("name", json.string(type_name(parameter_type)))])
  }
}

fn value_to_json(value: WorkloadValue) -> Json {
  case value {
    NullValue -> object([#("kind", json.string("null"))])
    BooleanValue(value:) -> kind_and_value("boolean", json.bool(value))
    IntegerValue(value:) -> kind_and_value("integer", json.int(value))
    FloatValue(value:) -> kind_and_value("float", json.float(value))
    TextValue(value:) -> kind_and_value("text", json.string(value))
    BytesValue(value:) ->
      kind_and_value("bytes", json.string(base16_encode(value)))
    DateValue(days_since_epoch:) ->
      kind_and_value("date", json.int(days_since_epoch))
    TimeValue(microseconds_since_midnight:) ->
      kind_and_value("time", json.int(microseconds_since_midnight))
    TimestampValue(microseconds_since_epoch:) ->
      kind_and_value("timestamp", json.int(microseconds_since_epoch))
    ArrayValue(elements:) ->
      kind_and_value(
        "array",
        preprocessed_array(map_list(elements, value_to_json)),
      )
  }
}

fn kind_and_value(kind: String, value: Json) -> Json {
  object([#("kind", json.string(kind)), #("value", value)])
}

fn source_to_json(source: ValueSource) -> Json {
  case source {
    Generated -> object([#("kind", json.string("generated"))])
    Recorded -> object([#("kind", json.string("recorded"))])
    Reused(step:, row:, column:) ->
      object([
        #("kind", json.string("reused")),
        #("step", json.int(step)),
        #("row", json.int(row)),
        #("column", json.int(column)),
      ])
  }
}

// Decoding --------------------------------------------------------------------

fn header_decoder() -> Decoder(Header) {
  use format <- field("format", string)
  case format == format_name {
    True -> header_fields_decoder()
    False -> failure(Header(0, "", 0, ""), format_name)
  }
}

fn header_fields_decoder() -> Decoder(Header) {
  use format_version <- field("version", int)
  use method <- field("method", string)
  use seed <- field("seed", int)
  use fixture_directory <- field("fixture_directory", string)
  success(Header(format_version:, method:, seed:, fixture_directory:))
}

fn session_decoder() -> Decoder(Session) {
  use fixture <- field("fixture", string)
  use steps <- field("steps", list(step_decoder()))
  success(Session(fixture:, steps:))
}

fn step_decoder() -> Decoder(Step) {
  use kind <- field("kind", string)
  case kind {
    "run" -> run_step_decoder()
    "reset" -> reset_step_decoder()
    "skip" -> skipped_step_decoder()
    _unknown -> failure(ResetStep(""), "run, reset or skip")
  }
}

fn run_step_decoder() -> Decoder(Step) {
  use sql <- field("sql", string)
  use parameters <- field("parameters", list(parameter_decoder()))
  use expectation <- field("expectation", expectation_decoder())
  success(RunStep(sql:, parameters:, expectation:))
}

fn reset_step_decoder() -> Decoder(Step) {
  use sql <- field("sql", string)
  success(ResetStep(sql:))
}

fn skipped_step_decoder() -> Decoder(Step) {
  use sql <- field("sql", string)
  use reason <- field("reason", skip_reason_decoder())
  success(SkippedStep(sql:, reason:))
}

fn expectation_decoder() -> Decoder(Expectation) {
  use kind <- field("kind", string)
  case kind {
    "rows" -> rows_expectation_decoder()
    "failure" -> success(ExpectFailure)
    _unknown -> failure(ExpectFailure, "rows or failure")
  }
}

fn rows_expectation_decoder() -> Decoder(Expectation) {
  use count <- field("count", int)
  success(ExpectRows(count:))
}

fn skip_reason_decoder() -> Decoder(SkipReason) {
  use kind <- field("kind", string)
  case kind {
    "statement_refused" -> statement_refused_decoder()
    "unsupported_type" -> unsupported_type_decoder()
    "describe_failed" -> describe_failed_decoder()
    "statement_not_described" -> success(StatementNotDescribed)
    _unknown -> failure(StatementNotDescribed, "a skip reason")
  }
}

fn statement_refused_decoder() -> Decoder(SkipReason) {
  use code <- field("code", string)
  use message <- field("message", string)
  success(StatementRefused(code:, message:))
}

fn unsupported_type_decoder() -> Decoder(SkipReason) {
  use type_name <- field("type_name", string)
  success(UnsupportedType(type_name:))
}

fn describe_failed_decoder() -> Decoder(SkipReason) {
  use detail <- field("detail", string)
  success(DescribeFailed(detail:))
}

fn parameter_decoder() -> Decoder(Parameter) {
  use parameter_type <- field("type", parameter_type_decoder())
  use value <- field("value", value_decoder())
  use source <- field("source", source_decoder())
  success(Parameter(parameter_type:, value:, source:))
}

fn parameter_type_decoder() -> Decoder(ParameterType) {
  use name <- field("name", string)
  case name {
    "enum" -> enum_type_decoder()
    "array" -> array_type_decoder()
    _scalar -> scalar_type_decoder(name)
  }
}

fn scalar_type_decoder(name: String) -> Decoder(ParameterType) {
  case scalar_type_of_name(name) {
    Ok(parameter_type) -> success(parameter_type)
    Error(Nil) -> failure(TextType, "a parameter type name")
  }
}

fn enum_type_decoder() -> Decoder(ParameterType) {
  use name <- field("enum_name", string)
  use labels <- field("labels", list(string))
  case labels {
    [first_label, ..other_labels] ->
      success(EnumType(name:, first_label:, other_labels:))
    [] -> failure(TextType, "an enum with a label")
  }
}

fn array_type_decoder() -> Decoder(ParameterType) {
  use element <- field("element", recursive(parameter_type_decoder))
  success(ArrayType(element:))
}

fn value_decoder() -> Decoder(WorkloadValue) {
  use kind <- field("kind", string)
  case kind {
    "null" -> success(NullValue)
    "boolean" -> field("value", bool, wrap(BooleanValue))
    "integer" -> field("value", int, wrap(IntegerValue))
    "float" ->
      field("value", one_of(float, [int |> map(to_float)]), wrap(FloatValue))
    "text" -> field("value", string, wrap(TextValue))
    "bytes" -> field("value", string, bytes_value)
    "date" -> field("value", int, wrap(DateValue))
    "time" -> field("value", int, wrap(TimeValue))
    "timestamp" -> field("value", int, wrap(TimestampValue))
    "array" -> field("value", list(recursive(value_decoder)), wrap(ArrayValue))
    _unknown -> failure(NullValue, "a value kind")
  }
}

fn wrap(make: fn(a) -> WorkloadValue) -> fn(a) -> Decoder(WorkloadValue) {
  fn(value) { success(make(value)) }
}

fn bytes_value(text: String) -> Decoder(WorkloadValue) {
  case base16_decode(text) {
    Ok(bytes) -> success(BytesValue(bytes))
    Error(Nil) -> failure(NullValue, "base 16 text")
  }
}

fn source_decoder() -> Decoder(ValueSource) {
  use kind <- field("kind", string)
  case kind {
    "generated" -> success(Generated)
    "recorded" -> success(Recorded)
    "reused" -> reused_source_decoder()
    _unknown -> failure(Generated, "generated, reused or recorded")
  }
}

fn reused_source_decoder() -> Decoder(ValueSource) {
  use step <- field("step", int)
  use row <- field("row", int)
  use column <- field("column", int)
  success(Reused(step:, row:, column:))
}
