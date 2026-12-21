//// Observe serialized parameters with the public recorder matching policy.
//// Playback writes the parameters using the recorded PostgreSQL types.
//// The key is captured before the answer is returned.

import dream_errors.{type Error, get_cause}
import dream_postgres/codec.{type Codec}
import dream_postgres/error.{type PostgresError, type Reason, EncodeFailed}
import dream_postgres/interceptor.{type Request}
import dream_postgres/pool.{stop_pool}
import dream_postgres/query.{
  type Query, affected, get_statement_sql, parameter, query,
}
import dream_postgres/raw.{
  type Cell, type TypeDescription, Binary, CommandResult, Null,
  ParameterDescription, StatementDescription, Text,
}
import dream_postgres/recorder.{create_sql_and_parameters_key, create_sql_key}
import dream_postgres/recording.{
  RecordedEntry, RecordedStatement, Recording, StatementReply, WrittenCell,
  WrittenParameters,
}
import fixtures/no_database.{start_matched_playback}
import fixtures/type_catalog.{all}
import gleam/bit_array.{base16_decode}
import gleam/erlang/process.{new_subject, receive, send}
import gleam/list.{append, length, map, repeat}
import gleam/option.{Some}
import gleam/result.{map_error, replace_error, try}
import gleam/string.{inspect, replace, split}

/// Encode one value through a real query against a playback connection.
pub fn write_cell(
  codec: Codec(a),
  value: a,
  description: TypeDescription,
) -> Result(Cell, String) {
  let subject = query("SELECT $1") |> parameter(codec, value)
  use response <- try(write_query(subject, [description]))
  use parameters <- try(map_error(response, format_reason))
  parse_cell(parameters)
}

/// Probe the type check that runs before the parameter writer.
pub fn check_parameter(
  value: a,
  codec: Codec(a),
  description: TypeDescription,
) -> Result(Result(String, Reason), String) {
  query("SELECT $1") |> parameter(codec, value) |> write_query([description])
}

/// Preserve query failures separately from failures to prepare the fixture.
pub fn write_query(
  subject: Query,
  types: List(TypeDescription),
) -> Result(Result(String, Reason), String) {
  let sql = get_statement_sql(subject)
  let keys = new_subject()
  use connection <- try(
    start_matched_playback(create_parameter_recording(sql, types), capture_key(
      _,
      keys,
    )),
  )
  let answer = affected(subject, connection)
  stop_pool(connection)
  read_key(answer, keys)
}

fn capture_key(request: Request, keys) {
  let sql_key = create_sql_key(request)
  let parameter_key = create_sql_and_parameters_key(request)
  send(keys, replace(parameter_key, sql_key <> "\n", ""))
  sql_key
}

fn read_key(answer: Result(Int, Error(PostgresError)), keys) {
  case answer {
    Error(failure) -> Ok(Error(get_cause(failure).reason))
    Ok(_) ->
      receive(keys, 1000)
      |> replace_error("Missing recorder key")
      |> result.map(Ok)
  }
}

fn format_reason(reason) {
  case reason {
    EncodeFailed(1, details) -> details
    other -> inspect(other)
  }
}

fn parse_cell(line) {
  case split(line, " ") {
    ["$1", _type, "null"] -> Ok(Null)
    ["$1", _type, "binary", hex] ->
      base16_decode(hex)
      |> result.map(Binary)
      |> replace_error("Invalid binary parameter")
    ["$1", _type, "text", hex] ->
      base16_decode(hex)
      |> result.map(Text)
      |> replace_error("Invalid text parameter")
    _ -> Error("Unexpected recorded parameter " <> line)
  }
}

/// An update with the parameter types the server would describe.
pub fn create_parameter_recording(sql, types) {
  let description =
    StatementDescription(parameters: map(types, describe_type), columns: [])
  let parameters =
    WrittenParameters(
      types:,
      parameters: repeat(WrittenCell(Null), length(types)),
    )
  let reply =
    StatementReply(
      description:,
      result: CommandResult(tag: "UPDATE 1", count: 1, rows: []),
    )
  let request =
    RecordedStatement(
      sql:,
      parameters: Some(parameters),
      types: append(all(), types),
      outcome: Ok(reply),
    )
  Recording(entries: [RecordedEntry(key: "statement\n" <> sql, request:)])
}

fn describe_type(description: TypeDescription) {
  ParameterDescription(description.id)
}
