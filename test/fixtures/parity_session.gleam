//// Run the same sequence on one real checked-out connection. The test
//// context contains only settings and operations until the test runs.

import dream_errors.{type Error, get_cause}
import dream_postgres/codec.{custom, int, nullable, range, text}
import dream_postgres/config.{
  type StatementCache, CacheStatements, set_pool_size, set_statement_cache,
}
import dream_postgres/error.{type PostgresError, Server}
import dream_postgres/pool.{
  type Connection, run_with_connection, start_pool, stop_pool,
}
import dream_postgres/query.{affected, all, one, parameter, query, run_sql}
import dream_postgres/row.{column, row, single}
import dream_postgres/sql_state.{sql_state_to_string}
import driver/servers.{type Server as DriverServer}
import fixtures/query_frames.{observe_statement}
import fixtures/server_pools.{config}
import gleam/function.{identity}
import gleam/list.{map, reverse, try_each}
import gleam/option.{None}
import gleam/result.{flatten, map_error, try}
import gleam/string.{inspect}

/// Settings and the SQL to execute before observing the result.
pub opaque type Session {
  Session(
    port: Int,
    cache: StatementCache,
    setup: List(fn(Connection) -> Result(Nil, String)),
  )
}

/// Start the test with a fresh session on the selected local backend.
pub fn create_session(port) {
  Session(port, CacheStatements(512), [])
}

/// Select the statement cache and fix the session time zone.
pub fn configure_session(cache, server: DriverServer, _previous: Session) {
  add_sql("SET TIME ZONE 'UTC'", Session(server.port, cache, []))
}

/// Queue a simple query on the held connection.
pub fn add_sql(sql, session) {
  add_step(session, fn(held) { run_sql(sql, held) |> map_error(inspect) })
}

/// Queue an extended query, including automatic revalidation if needed.
pub fn add_statement(sql, session) {
  add_step(session, fn(held) {
    use _count <- try(affected(query(sql), held) |> map_error(inspect))
    Ok(Nil)
  })
}

/// Verify a refusal before the next operation.
pub fn require_failure(sql, expected, session) {
  add_step(session, fn(held) {
    use code <- try(read_failure(sql, held))
    case code == expected {
      True -> Ok(Nil)
      False -> Error("Expected " <> expected <> ", got " <> code)
    }
  })
}

/// Keep the entire sequence on the same checkout, including transactions.
pub fn run_session(session: Session, run) {
  let options =
    config(session.port)
    |> set_pool_size(1)
    |> set_statement_cache(session.cache)
  use pool <- try(start_pool(options) |> map_error(inspect))
  let result =
    run_with_connection(pool, run: fn(held) {
      use Nil <- try(try_each(reverse(session.setup), fn(step) { step(held) }))
      run(held)
    })
  stop_pool(pool)
  result |> map_error(inspect) |> flatten
}

/// Apply session parameters through PostgreSQL's parameterized SQL API.
pub fn read_settings(port, settings, sql) {
  use held <- run_session(create_session(port))
  use Nil <- try(try_each(settings, apply_setting(_, held)))
  read_rows(sql, held)
}

/// Execute the command with text results and keep its raw rows.
pub fn read_rows(sql, held) {
  use #(#(_description, result), _count) <- try(observe_statement(
    affected(query(sql), _),
    held,
  ))
  Ok(result.rows)
}

/// Read a full command tag even when it includes a count.
pub fn read_tag(sql, held) {
  use #(#(_description, result), _count) <- try(observe_statement(
    affected(query(sql), _),
    held,
  ))
  Ok(result.tag)
}

/// Obtain the final description after the caller's statement is validated.
pub fn read_names(sql, held) {
  use #(#(description, _result), _count) <- try(observe_statement(
    affected(query(sql), _),
    held,
  ))
  Ok(map(description.columns, fn(column) { column.name }))
}

/// An error must be a server refusal with a SQLSTATE.
pub fn read_failure(sql, held) {
  affected(query(sql), held) |> read_server_code
}

/// Distinguish PostgreSQL failures from local validation errors.
pub fn read_server_code(result: Result(Int, Error(PostgresError))) {
  case result {
    Ok(value) -> Error("Expected a server refusal, got " <> inspect(value))
    Error(error) -> check_server(get_cause(error).reason)
  }
}

/// Request binary, text and binary values in a single row.
pub fn read_formats(held) {
  let sql = "SELECT 1::int4, 'dream=r/dream'::aclitem, '[1,2]'::int4range"
  read_cells(all(query(sql), mixed_row(), _), held)
}

/// Send an ACL in its text representation.
pub fn read_acl(held) {
  let select =
    query("SELECT $1::aclitem::text") |> parameter(acl(), "dream=r/dream")
  read_cells(affected(select, _), held)
}

/// NULL still has a declared parameter type.
pub fn read_null_acl(held) {
  let select = query("SELECT $1::aclitem") |> parameter(nullable(acl()), None)
  read_cells(affected(select, _), held)
}

/// Check each format on input and output.
pub fn read_acl_row(held) {
  let insert =
    query("INSERT INTO parity_acl (id, acl) VALUES ($1, $2)")
    |> parameter(int, 7)
    |> parameter(acl(), "dream=arw/dream")
  use _count <- try(affected(insert, held) |> map_error(inspect))
  read_cells(all(query("SELECT id, acl FROM parity_acl"), acl_row(), _), held)
}

fn add_step(session: Session, step) {
  Ok(Session(..session, setup: [step, ..session.setup]))
}

fn apply_setting(setting: #(String, String), held) {
  let sql =
    query("SELECT set_config($1, $2, false)")
    |> parameter(text, setting.0)
    |> parameter(text, setting.1)
  use _value <- try(one(sql, single(text), held) |> map_error(inspect))
  Ok(Nil)
}

fn check_server(reason) {
  case reason {
    Server(report) -> Ok(sql_state_to_string(report.sql_state))
    other -> Error("Expected a PostgreSQL report, got " <> inspect(other))
  }
}

fn acl() {
  custom(
    type_name: "aclitem",
    to_text: identity,
    from_text: Ok,
    placeholder: "dream=r/dream",
  )
}

fn mixed_row() {
  use id <- column(int)
  use rights <- column(acl())
  use interval <- column(range(int))
  row(#(id, rights, interval))
}

fn acl_row() {
  use id <- column(int)
  use rights <- column(acl())
  row(#(id, rights))
}

fn read_cells(run, held) {
  use #(#(_description, result), _rows) <- try(observe_statement(run, held))
  Ok(result.rows)
}
