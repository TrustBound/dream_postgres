//// Use one public pool session for the table, ALTER and prepared SQL.
//// A command interceptor sees the actual description of each execution.

import dream_errors.{get_cause}
import dream_postgres/boot_check.{command_check, validate_queries}
import dream_postgres/codec.{int}
import dream_postgres/config.{set_pool_size}
import dream_postgres/error.{type Reason, ColumnCountMismatch}
import dream_postgres/interceptor.{StatementAnswer}
import dream_postgres/pool.{
  type Connection, add_connection_interceptor, start_pool, stop_pool,
}
import dream_postgres/query.{affected, all, query, run_sql}
import dream_postgres/raw.{type StatementDescription}
import dream_postgres/row.{column, row}
import dream_postgres/server_text.{describe, start_connection, stop_connection}
import fixtures/server_pools.{config}
import gleam/bit_array.{from_string}
import gleam/erlang/process.{new_subject, receive, send}
import gleam/result.{map_error, replace, try}
import gleam/string.{inspect}

/// The cached description before the change and the server's replacement.
pub type StaleOutcome {
  StaleOutcome(
    prepared: StatementDescription(String),
    ran: StatementDescription(String),
  )
}

const create_table_sql =
  "CREATE TEMPORARY TABLE prepared_after_change (a int, b int, c int)"

const select_all_sql = "SELECT * FROM prepared_after_change"

/// Check the changed schema with a fresh boot check before executing again.
pub fn prepare_around_change(
  port: Int,
  change_sql: String,
) -> Result(
  #(StatementDescription(String), StatementDescription(String)),
  String,
) {
  use pool, first <- with_change(port, change_sql)
  use Nil <- try(refresh(pool))
  use second <- try(read_description(pool))
  Ok(#(first, second))
}

/// The new two-column reader must work on the first run after validation.
pub fn run_after_changed_prepare(
  port: Int,
  change_sql: String,
) -> Result(Nil, String) {
  use pool, _first <- with_change(port, change_sql)
  use Nil <- try(refresh(pool))
  all(query(select_all_sql), two_columns(), pool)
  |> replace(Nil)
  |> map_error(inspect)
}

/// First prove the cache still requires three columns. Then run without
/// a fixed reader so the server can reject the old plan and replace it.
pub fn prepare_and_run_after_change(
  port: Int,
  change_sql: String,
) -> Result(StaleOutcome, String) {
  use pool, prepared <- with_change(port, change_sql)
  use Nil <- try(check_cached_reader(pool))
  use ran <- try(read_description(pool))
  Ok(StaleOutcome(prepared:, ran:))
}

/// The public server-text connection describes SQL on precisely the
/// session we stopped. A pool would detect the stopped pool instead.
pub fn describe_on_stopped_connection(port: Int) -> Result(Reason, String) {
  use session <- try(
    start_connection(config(port), options: "") |> map_error(inspect),
  )
  stop_connection(session)
  case describe(session, from_string(select_all_sql)) {
    Error(failure) -> Ok(get_cause(failure).reason)
    Ok(description) ->
      Error("Stopped connection described SQL: " <> inspect(description))
  }
}

fn with_change(port, sql, run) {
  use pool <- try(
    config(port) |> set_pool_size(1) |> start_pool |> map_error(inspect),
  )
  let outcome = change_schema(pool, sql, run)
  stop_pool(pool)
  outcome
}

fn change_schema(pool, sql, run) {
  use Nil <- try(run_sql(create_table_sql, pool) |> map_error(inspect))
  use first <- try(read_description(pool))
  use Nil <- try(run_sql(sql, pool) |> map_error(inspect))
  run(pool, first)
}

fn refresh(pool) {
  validate_queries([[command_check(query(select_all_sql))]], pool)
  |> map_error(inspect)
}

fn two_columns() {
  use a <- column(int)
  use b <- column(int)
  row(#(a, b))
}

fn check_cached_reader(pool) {
  case all(query(select_all_sql), two_columns(), pool) {
    Error(failure) -> check_mismatch(get_cause(failure).reason)
    Ok(rows) ->
      Error(
        "A two-column reader accepted the cached three-column plan: "
        <> inspect(rows),
      )
  }
}

fn check_mismatch(reason) {
  case reason {
    ColumnCountMismatch(expected: 2, got: 3) -> Ok(Nil)
    other -> Error(inspect(other))
  }
}

fn read_description(pool: Connection) {
  let descriptions = new_subject()
  let observed =
    add_connection_interceptor(pool, using: fn(request, next) {
      record_answer(descriptions, request, next)
    })
  use _count <- try(
    affected(query(select_all_sql), observed) |> map_error(inspect),
  )
  receive(descriptions, 0)
  |> map_error(fn(_missing) { "The command returned no statement description" })
}

fn record_answer(descriptions, request, next) {
  let result = next(request)
  case result {
    Ok(StatementAnswer(description:, ..)) -> send(descriptions, description)
    _ -> Nil
  }
  result
}
