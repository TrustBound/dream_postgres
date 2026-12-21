//// Inspect the saved file, independently of the live values returned to
//// the application. Each test gets a unique path and a dedicated session.

import dream_errors.{type Error, get_cause}
import dream_postgres/codec.{text}
import dream_postgres/config.{
  type Config, add_secret_column, record, set_pool_size,
}
import dream_postgres/error.{type PostgresError, type Reason}
import dream_postgres/pool.{start_pool, stop_pool}
import dream_postgres/query.{affected, one, query}
import dream_postgres/raw.{type Cell, StatementDescription}
import dream_postgres/recorder.{Record, mode, start_recorder}
import dream_postgres/recording.{
  RecordedEntry, RecordedStatement, parse_recording,
}
import dream_postgres/row.{single}
import driver/proxy.{finish_script, start_proxy, start_script, stop_proxy}
import driver/servers.{first_driver_server}
import fixtures/column_description.{new}
import fixtures/query_peer.{describe_statement}
import fixtures/recording_paths.{unique}
import fixtures/server_pools.{config}
import gleam/result.{map_error, try}
import gleam/string.{inspect}
import simplifile.{create_directory_all, delete, read_bits}

const directory = "build/redaction"

/// The database for one redaction case.
pub fn settings() -> Config {
  config(first_driver_server.port) |> set_pool_size(1)
}

/// Return the SQL or the failure reported during recording.
pub fn read_sql(configuration, sql) {
  use saved <- result.map(read_statement(configuration, sql))
  use result <- result.map(saved)
  result.0
}

/// Return only the cells on disk, or the reason no cells could be saved.
pub fn read_rows(configuration, sql) {
  use saved <- result.map(read_statement(configuration, sql))
  use result <- result.map(saved)
  result.1
}

/// The database advertises a secret column whose OID is absent. The
/// public catalog must reject it before a token can reach the recorder.
pub fn read_unknown_column() {
  use #(port, proxy) <- try(start_proxy(first_driver_server.port))
  let result = record_unknown(port, proxy)
  stop_proxy(proxy)
  result
}

fn record_unknown(port, proxy) {
  use Nil <- try(create_directory_all(directory) |> map_error(inspect))
  let path = unique(in: directory, name: "unknown")
  use active <- try(
    recorder.recorder(file: path)
    |> mode(Record)
    |> start_recorder
    |> map_error(inspect),
  )
  use pool <- try(
    config(port)
    |> set_pool_size(1)
    |> add_secret_column("token", text, with: "redacted")
    |> record(active)
    |> start_pool
    |> map_error(inspect),
  )
  let result = query_unknown(proxy, pool)
  stop_pool(pool)
  let saved = read_file(path)
  use Nil <- try(delete(path) |> map_error(inspect))
  use original <- try(saved)
  use data <- try(map_error(original, inspect))
  verify_single_query(data, result)
}

fn verify_single_query(data: #(String, List(List(Cell))), result) {
  case data.0 {
    "SELECT 'warm'::text" -> result
    _ -> Error("The recorder saved a query with an unknown column type")
  }
}

fn query_unknown(proxy, pool) {
  use _initial <- try(
    one(query("SELECT 'warm'::text"), single(text), pool) |> map_error(inspect),
  )
  let description =
    StatementDescription(parameters: [], columns: [new("token", 2_147_483_600)])
  let script = start_script(proxy, [describe_statement(description)])
  let result = one(query("SELECT 'private'::text AS token"), single(text), pool)
  use Nil <- try(finish_script(script))
  Ok(map_error(result, reason))
}

fn read_statement(
  configuration,
  sql,
) -> Result(Result(#(String, List(List(Cell))), Reason), String) {
  use Nil <- try(create_directory_all(directory) |> map_error(inspect))
  let path = unique(in: directory, name: "secret")
  use active <- try(
    recorder.recorder(file: path)
    |> mode(Record)
    |> start_recorder
    |> map_error(inspect),
  )
  use pool <- try(
    record(configuration, active) |> start_pool |> map_error(inspect),
  )
  let result = affected(query(sql), pool)
  stop_pool(pool)
  let saved = load_statement(path, result)
  use Nil <- try(delete(path) |> map_error(inspect))
  saved
}

fn reason(error: Error(PostgresError)) {
  get_cause(error).reason
}

fn load_statement(path, result) {
  case result {
    Error(error) -> Ok(Error(reason(error)))
    Ok(_count) -> read_file(path)
  }
}

fn read_file(path) {
  use bytes <- try(read_bits(path) |> map_error(inspect))
  use contents <- try(parse_recording(bytes) |> map_error(inspect))
  case contents.entries {
    [
      RecordedEntry(
        request: RecordedStatement(sql:, outcome: Ok(reply), ..),
        ..,
      ),
    ] -> Ok(Ok(#(sql, reply.result.rows)))
    _ -> Error("Expected a single recorded statement")
  }
}
