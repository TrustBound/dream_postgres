//// Answer the type lookup on a real client connection. Only simple SQL
//// runs before the script, so a previous query cannot warm the catalog.

import dream_errors.{get_cause}
import dream_postgres/config.{set_pool_size}
import dream_postgres/error.{type Reason}
import dream_postgres/interceptor.{StatementAnswer}
import dream_postgres/pool.{add_connection_interceptor, start_pool, stop_pool}
import dream_postgres/query.{affected, all, query, run_sql}
import dream_postgres/raw.{
  type Cell, type TypeDescription, Null, StatementDescription, Text,
}
import dream_postgres/row.{single}
import driver/proxy.{
  type Exchange, Prepare, finish_script, start_proxy, start_script, stop_proxy,
}
import driver/servers.{first_driver_server}
import fixtures/column_description.{new}
import fixtures/query_peer.{
  catalog_rows, describe_statement, empty_result, encode_description,
}
import fixtures/server_pools.{config}
import gleam/erlang/process.{new_subject, receive, send}
import gleam/result.{map_error, try}
import gleam/string.{inspect}

/// Read the result types and their parts for an actual query on this connection.
pub fn read_statement_types(sql, connection) {
  read_answer(connection, affected(query(sql), _))
}

/// Inspect every type the public statement interceptor received.
pub fn read_types(
  type_id: Int,
  rows: List(List(Cell)),
) -> Result(List(TypeDescription), String) {
  run_peer(type_id, [catalog_rows(rows), empty_result()], read_command)
}

/// Check the codec against the descriptions of the domain and its parts.
pub fn read_with_codec(type_id, rows, codec) {
  run_peer(type_id, [catalog_rows(rows), empty_result()], read_column(codec, _))
}

/// A lookup that must fail before the application can execute its query.
pub fn rejected_lookup(
  type_id: Int,
  reply: Exchange,
) -> Result(Reason, String) {
  run_peer(type_id, [reply], read_failure)
}

/// A stray BindComplete after ReadyForQuery breaks the connection
/// between preparing the statement and loading its result type.
pub fn interrupt_lookup() -> Result(Reason, String) {
  let description = StatementDescription([], [new("value", 23)])
  let bytes = encode_description(description)
  run_exchanges([Prepare(<<bytes:bits, "2", 4:32>>)], read_failure)
}

/// An OID with an unknown PostgreSQL type kind.
pub fn invalid_kind() {
  catalog_rows([type_row("x", "0")])
}

/// A domain referring to a missing base type.
pub fn missing_part() {
  catalog_rows([type_row("d", "90001")])
}

/// A domain whose base is itself.
pub fn circular_domain() {
  catalog_rows([type_row("d", "90000")])
}

fn type_row(kind, base) {
  [
    Text(<<"type">>),
    Text(<<"90000">>),
    Null,
    Text(<<"public">>),
    Text(<<"example">>),
    Text(<<kind:utf8>>),
    Text(<<"N">>),
    Text(<<"0">>),
    Text(<<base:utf8>>),
    Text(<<"0">>),
    Text(<<"0">>),
  ]
}

fn run_peer(type_id, replies, run) {
  let description = StatementDescription([], [new("value", type_id)])
  run_exchanges([describe_statement(description), ..replies], run)
}

fn run_exchanges(replies, run) {
  use #(port, proxy) <- try(start_proxy(first_driver_server.port))
  let result = run_session(port, proxy, replies, run)
  stop_proxy(proxy)
  result
}

fn run_session(port, proxy, replies, run) {
  use pool <- try(
    config(port) |> set_pool_size(1) |> start_pool |> map_error(inspect),
  )
  let result = after_login(pool, proxy, replies, run)
  stop_pool(pool)
  result
}

fn after_login(pool, proxy, replies, run) {
  use Nil <- try(run_sql("SELECT 1", pool) |> map_error(inspect))
  let script = start_script(proxy, replies)
  let answer = run(pool)
  use Nil <- try(finish_script(script))
  answer
}

fn read_command(pool) {
  read_statement_types("SELECT value", pool)
}

fn read_column(codec, pool) {
  read_answer(pool, all(query("SELECT value"), single(codec), _))
}

fn read_answer(pool, run) {
  let reports = new_subject()
  let connection =
    add_connection_interceptor(pool, using: fn(request, next) {
      record_types(reports, request, next)
    })
  use _result <- try(run(connection) |> map_error(inspect))
  receive(reports, 0)
  |> map_error(fn(_missing) { "No type descriptions reached the interceptor" })
}

fn record_types(reports, request, next) {
  let result = next(request)
  case result {
    Ok(StatementAnswer(types:, ..)) -> send(reports, types)
    _ -> Nil
  }
  result
}

fn read_failure(pool) {
  case affected(query("SELECT value"), pool) {
    Error(error) -> Ok(get_cause(error).reason)
    Ok(count) ->
      Error(
        "The invalid catalog allowed the command to affect "
        <> inspect(count)
        <> " rows",
      )
  }
}
