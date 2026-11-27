//// The recorded queries of the proxy tests: one fixture file for each
//// test, with each query's SQL and its recorded response, in the order
//// the test ran them. The files store no parameter values.
////
//// The shape of a file:
////
//// ```json
//// {"queries": [{"hash": "21ee5b",
////               "request": {"sql": "SELECT ..."},
////               "response": {"type": "success", "count": 1,
////                            "rows": [{"type": "Array", "value": [...]}]}}]}
//// ```
////
//// An error response has `error_code`, `error_name` and `error_message`
//// in place of `count` and `rows`.

import gleam/bit_array.{base16_decode}
import gleam/dynamic/decode.{
  type Decoder, bool, failure, field, float, int, list, map, one_of, recursive,
  string, success,
}
import gleam/int.{to_float}
import gleam/json.{type DecodeError, parse}
import gleam/list.{filter, sort, try_map}
import gleam/result.{map as map_ok, map_error, try}
import gleam/string.{compare, ends_with}
import simplifile.{type FileError, read, read_directory}

/// One value of a recorded row, as the recorder wrote it.
pub type RecordedValue {
  RecordedString(value: String)
  RecordedInteger(value: Int)
  RecordedFloat(value: Float)
  RecordedBoolean(value: Bool)
  /// The recorder writes bytes, for example a UUID, as base 16 text.
  RecordedBytes(value: BitArray)
  RecordedNull
  RecordedArray(elements: List(RecordedValue))
}

/// The recorded response of one query.
pub type RecordedResponse {
  /// The query worked. `count` is the row count of its result.
  RecordedSuccess(count: Int, rows: List(List(RecordedValue)))
  /// The query failed. The recorder keeps the client's error, not the
  /// SQLSTATE.
  RecordedFailure(code: String, name: String, message: String)
}

/// One recorded query.
pub type RecordedQuery {
  RecordedQuery(hash: String, sql: String, response: RecordedResponse)
}

/// One fixture file: the queries of one test, in order.
pub type FixtureFile {
  FixtureFile(name: String, queries: List(RecordedQuery))
}

/// Why the fixture files could not be read.
pub type FixtureError {
  FixtureDirectoryUnreadable(path: String, error: FileError)
  FixtureFileUnreadable(path: String, error: FileError)
  FixtureFileUndecodable(path: String, error: DecodeError)
}

/// Parses the text of one fixture file.
///
/// ## Parameters
///
/// - `name`: the file name, kept with the queries
/// - `text`: the JSON text of the file
///
/// ## Returns
///
/// - `Ok(FixtureFile)`: the queries, in order
/// - `Error(DecodeError)`: the text is not a fixture file
pub fn parse_fixture(
  name: String,
  text: String,
) -> Result(FixtureFile, DecodeError) {
  parse(text, queries_decoder())
  |> map_ok(FixtureFile(name, _))
}

/// Reads each `.json` file of a directory, in the order of their names.
///
/// ## Parameters
///
/// - `directory`: the directory of the fixture files
///
/// ## Returns
///
/// - `Ok(files)`: the files, sorted by name
/// - `Error(FixtureError)`: the directory or a file could not be read or
///   parsed
pub fn read_fixture_directory(
  directory: String,
) -> Result(List(FixtureFile), FixtureError) {
  use names <- try(
    read_directory(directory)
    |> map_error(FixtureDirectoryUnreadable(directory, _)),
  )
  names
  |> filter(ends_with(_, ".json"))
  |> sort(compare)
  |> try_map(read_fixture(directory, _))
}

fn read_fixture(
  directory: String,
  name: String,
) -> Result(FixtureFile, FixtureError) {
  let path = directory <> "/" <> name
  use text <- try(read(path) |> map_error(FixtureFileUnreadable(path, _)))
  parse_fixture(name, text) |> map_error(FixtureFileUndecodable(path, _))
}

// Decoders --------------------------------------------------------------------

fn queries_decoder() -> Decoder(List(RecordedQuery)) {
  use queries <- field("queries", list(query_decoder()))
  success(queries)
}

fn query_decoder() -> Decoder(RecordedQuery) {
  use hash <- field("hash", string)
  use sql <- field("request", sql_decoder())
  use response <- field("response", response_decoder())
  success(RecordedQuery(hash:, sql:, response:))
}

fn sql_decoder() -> Decoder(String) {
  use sql <- field("sql", string)
  success(sql)
}

fn response_decoder() -> Decoder(RecordedResponse) {
  use kind <- field("type", string)
  case kind {
    "success" -> success_decoder()
    "error" -> failure_decoder()
    _unknown -> failure(RecordedSuccess(0, []), "success or error")
  }
}

fn success_decoder() -> Decoder(RecordedResponse) {
  use count <- field("count", int)
  use rows <- field("rows", list(row_decoder()))
  success(RecordedSuccess(count:, rows:))
}

fn failure_decoder() -> Decoder(RecordedResponse) {
  use code <- field("error_code", string)
  use name <- field("error_name", string)
  use message <- field("error_message", string)
  success(RecordedFailure(code:, name:, message:))
}

/// A row is an `Array` value: its elements are the columns.
fn row_decoder() -> Decoder(List(RecordedValue)) {
  use kind <- field("type", string)
  case kind {
    "Array" -> elements_decoder()
    _other -> failure([], "a row of type Array")
  }
}

fn elements_decoder() -> Decoder(List(RecordedValue)) {
  use elements <- field("value", list(recursive(value_decoder)))
  success(elements)
}

fn value_decoder() -> Decoder(RecordedValue) {
  use kind <- field("type", string)
  case kind {
    "String" -> string_value_decoder()
    "Int" -> integer_value_decoder()
    "Float" -> float_value_decoder()
    "Bool" -> boolean_value_decoder()
    "BitArray" -> bytes_value_decoder()
    "Nil" -> success(RecordedNull)
    "Array" -> elements_decoder() |> map(RecordedArray)
    _unknown -> failure(RecordedNull, "a recorded value type")
  }
}

fn string_value_decoder() -> Decoder(RecordedValue) {
  use value <- field("value", string)
  success(RecordedString(value))
}

fn integer_value_decoder() -> Decoder(RecordedValue) {
  use value <- field("value", int)
  success(RecordedInteger(value))
}

fn float_value_decoder() -> Decoder(RecordedValue) {
  use value <- field("value", one_of(float, [int |> map(to_float)]))
  success(RecordedFloat(value))
}

fn boolean_value_decoder() -> Decoder(RecordedValue) {
  use value <- field("value", bool)
  success(RecordedBoolean(value))
}

fn bytes_value_decoder() -> Decoder(RecordedValue) {
  use text <- field("value", string)
  case base16_decode(text) {
    Ok(bytes) -> success(RecordedBytes(bytes))
    Error(Nil) -> failure(RecordedBytes(<<>>), "base 16 text")
  }
}
