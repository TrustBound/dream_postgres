//// Refuse a real pool's first connection and inspect its public error.

import dream_errors.{type Error, get_cause}
import dream_postgres/boot_check.{
  command_check, load_schema_fingerprint, validate_queries,
}
import dream_postgres/codec.{field, int}
import dream_postgres/config.{set_pool_size}
import dream_postgres/copy.{run_copy_from}
import dream_postgres/error.{
  type PostgresError, type Reason, ConnectFailed, ConnectionRefused,
}
import dream_postgres/pool.{start_pool, stop_pool}
import dream_postgres/query.{affected, one, query, run_sql}
import dream_postgres/row.{single}
import dream_postgres/table.{table}
import driver/fake_server.{free_port}
import fixtures/server_pools.{config}
import gleam/result.{map_error, try}
import gleam/string.{inspect}

/// A public request which must wait for a connected member.
pub type Operation {
  PrepareQuery
  ExecuteQuery
  FetchRow
  SimpleStatement
  CopyRows
  InspectTypes
}

/// Return the observed reason and the exact endpoint we closed.
pub fn read_refused_endpoint(
  operation: Operation,
) -> Result(#(Reason, Reason), String) {
  let port = free_port()
  use pool <- try(
    config(port) |> set_pool_size(1) |> start_pool |> map_error(inspect),
  )
  let result = request(operation, pool)
  stop_pool(pool)
  use reason <- try(result)
  Ok(#(reason, ConnectFailed(ConnectionRefused("localhost", port))))
}

fn request(operation, pool) {
  let command = query("SELECT 1")
  case operation {
    PrepareQuery ->
      check_prepare(validate_queries([[command_check(command)]], pool))
    ExecuteQuery -> read_failure(affected(command, pool))
    FetchRow -> read_failure(one(command, single(int), pool))
    SimpleStatement -> read_failure(run_sql("SELECT 1", pool))
    CopyRows ->
      read_failure(run_copy_from(
        pool,
        into: table("items"),
        columns: ["n"],
        rows: [1],
        write: write_value,
      ))
    InspectTypes -> read_failure(load_schema_fingerprint([], ["int4"], pool))
  }
}

fn write_value(value) {
  [field(int, value)]
}

fn check_prepare(result: Result(Nil, List(Error(PostgresError)))) {
  case result {
    Error([failure]) -> Ok(get_cause(failure).reason)
    other -> Error("Expected one refused command: " <> inspect(other))
  }
}

fn read_failure(result: Result(a, Error(PostgresError))) {
  case result {
    Error(failure) -> Ok(get_cause(failure).reason)
    Ok(_) -> Error("The endpoint accepted a connection")
  }
}
