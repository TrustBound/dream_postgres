//// Integration peer for the public query runners. PostgreSQL authenticates
//// the session and supplies its catalog. The proxy then emulates a server
//// response while checking the exact request a production client sent.

import dream_postgres/codec.{int}
import dream_postgres/config.{
  type Config, type StatementCache, CacheStatements, TimeoutAfter, set_pool_size,
  set_query_timeout, set_statement_cache,
}
import dream_postgres/pool.{type Connection, start_pool, stop_pool}
import dream_postgres/query.{affected, one, query, run_sql}
import dream_postgres/raw.{
  type Cell, type ColumnDescription, type ParameterDescription,
  type StatementDescription, Binary, Null, Text,
}
import dream_postgres/row.{single}
import driver/proxy.{
  type Exchange, Bind, Cancel, Execute, Portal, Prepare, finish_script,
  read_bind, start_proxy, start_script, stop_proxy, watch_bind,
}
import driver/servers.{first_driver_server}
import driver/test_tracer.{
  type RecordedSpan, install_test_tracer, record_spans_here, spans_now,
}
import fixtures/server_pools.{config}
import gleam/bit_array.{byte_size, concat}
import gleam/int.{to_string}
import gleam/list.{length, map}
import gleam/result.{map_error, try}
import gleam/string.{inspect}

/// Run against the real catalog and return both the result and the public spans.
pub fn run_named(
  steps: List(Exchange),
  run: fn(Connection) -> a,
) -> Result(#(a, List(String)), String) {
  install_test_tracer()
  run_script(steps, read_spans(run, _))
}

/// Run one operation on a new isolated session.
pub fn run_script(
  steps: List(Exchange),
  run: fn(Connection) -> a,
) -> Result(a, String) {
  run_with_cache(CacheStatements(32), steps, run)
}

/// Select the cache mode when testing statement eviction and unnamed portals.
pub fn run_with_cache(
  cache: StatementCache,
  steps: List(Exchange),
  run: fn(Connection) -> a,
) -> Result(a, String) {
  run_configured(set_statement_cache(_, cache), steps, run)
}

/// Keep the authenticated connection while selecting an event destination.
pub fn run_configured(
  configure: fn(Config) -> Config,
  steps: List(Exchange),
  run: fn(Connection) -> a,
) -> Result(a, String) {
  use #(port, proxy) <- try(start_proxy(first_driver_server.port))
  let result = run_session(port, proxy, configure, steps, run)
  stop_proxy(proxy)
  result
}

/// Describe a statement, then return its rows in one response.
pub fn returning(description, rows) {
  [describe_statement(description), Execute(reply(rows))]
}

/// Parse and describe a statement using PostgreSQL protocol v3.
pub fn describe_statement(description: StatementDescription(String)) {
  Prepare(encode_description(description))
}

/// Return the description frames, including the final ReadyForQuery.
pub fn encode_description(description: StatementDescription(String)) {
  let types = concat(map(description.parameters, parameter_type))
  let parameters =
    frame(116, <<{ length(description.parameters) }:16, types:bits>>)
  let columns = describe_columns(description.columns)
  <<"1", 4:32, parameters:bits, columns:bits, "Z", 5:32, "I">>
}

/// Bind and execute with specific input and output formats.
pub fn check_bind(values, rows) {
  Bind(values, reply(rows))
}

/// Report a cached plan invalidation without executing the statement.
pub fn reject_stale_binding(values) {
  Bind(values, refusal("0A000", "cached plan must not change result type"))
}

/// Wait for a separate cancellation connection, then acknowledge it.
pub fn cancel_request(tag) {
  Cancel(tag, refusal("57014", "canceling statement due to user request"))
}

/// Check the result formats on a command with nested PostgreSQL types.
pub fn read_command_formats() -> Result(#(Int, BitArray), String) {
  use #(port, proxy) <- try(start_proxy(first_driver_server.port))
  let result = run_command(port, proxy)
  stop_proxy(proxy)
  result
}

/// An unnamed catalog query has one format per field. Send the format
/// with its data, so even an unexpected binary value reaches the client.
pub fn catalog_rows(rows: List(List(Cell))) -> Exchange {
  let columns = case rows {
    [] -> []
    [first, ..] -> map(first, format_column)
  }
  let fields = frame(84, <<{ length(columns) }:16, { concat(columns) }:bits>>)
  let data = concat(map(rows, serialize_row))
  let count = to_string(length(rows))
  let complete = frame(67, <<"SELECT ", count:utf8, 0>>)
  Portal(<<
    "1",
    4:32,
    "2",
    4:32,
    fields:bits,
    data:bits,
    complete:bits,
    "Z",
    5:32,
    "I",
  >>)
}

/// Bind and execute the statement after the column check passed.
pub fn empty_result() -> Exchange {
  Execute(reply([]))
}

fn format_column(cell) {
  let format = case cell {
    Binary(_) -> 1
    _ -> 0
  }
  <<"value", 0, 0:32, 0:16, 25:32, -1:16, -1:32, format:16>>
}

fn run_command(port, proxy) {
  use pool <- try(
    config(port) |> set_pool_size(1) |> start_pool |> map_error(inspect),
  )
  let result = command_formats(proxy, pool)
  stop_pool(pool)
  result
}

fn command_formats(proxy, pool) {
  use Nil <- try(
    run_sql(
      "CREATE DOMAIN pg_temp.positive AS int4 CHECK (VALUE > 0); CREATE TYPE pg_temp.pair AS (id int4, value text)",
      pool,
    )
    |> map_error(inspect),
  )
  let subject =
    query(
      "SELECT ARRAY[1], 1::pg_temp.positive, int4multirange(int4range(1,3)), (1,'a')::pg_temp.pair, 1",
    )
  use _primed <- try(affected(subject, pool) |> map_error(inspect))
  let watch = watch_bind(proxy)
  use count <- try(affected(subject, pool) |> map_error(inspect))
  use bytes <- try(read_bind(watch))
  Ok(#(count, bytes))
}

fn read_spans(run, connection) {
  record_spans_here()
  let value = run(connection)
  #(value, map(spans_now(), span_name))
}

fn span_name(span: RecordedSpan) {
  span.name
}

fn run_session(port, proxy, configure, steps, run) {
  use pool <- try(
    config(port)
    |> set_pool_size(1)
    |> set_query_timeout(TimeoutAfter(700))
    |> configure
    |> start_pool
    |> map_error(inspect),
  )
  let result = after_login(proxy, steps, run, pool)
  stop_pool(pool)
  result
}

fn after_login(proxy, steps, run, pool) {
  use _started <- try(
    one(query("SELECT 17::int4"), single(int), pool) |> map_error(inspect),
  )
  let script = start_script(proxy, steps)
  let result = run(pool)
  use Nil <- try(finish_script(script))
  Ok(result)
}

fn frame(tag, fields) {
  <<tag, { byte_size(fields) + 4 }:32, fields:bits>>
}

fn parameter_type(parameter: ParameterDescription) {
  <<parameter.type_id:32>>
}

fn describe_columns(columns) {
  case columns {
    [] -> <<"n", 4:32>>
    _ ->
      frame(84, <<
        { length(columns) }:16,
        { concat(map(columns, describe_column)) }:bits,
      >>)
  }
}

fn describe_column(column: ColumnDescription(String)) {
  <<column.name:utf8, 0, 0:32, 0:16, column.type_id:32, -1:16, -1:32, 0:16>>
}

fn reply(rows) {
  let data = concat(map(rows, serialize_row))
  let count = to_string(length(rows))
  let complete = frame(67, <<"SELECT ", count:utf8, 0>>)
  <<"2", 4:32, data:bits, complete:bits, "Z", 5:32, "I">>
}

fn serialize_row(cells) {
  frame(68, <<
    { length(cells) }:16,
    { concat(map(cells, serialize_cell)) }:bits,
  >>)
}

fn serialize_cell(cell: Cell) {
  case cell {
    Null -> <<-1:32>>
    Binary(bytes) | Text(bytes) -> <<{ byte_size(bytes) }:32, bytes:bits>>
  }
}

fn refusal(code, message) {
  let report =
    frame(69, <<
      "SERROR",
      0,
      "VERROR",
      0,
      "C",
      code:utf8,
      0,
      "M",
      message:utf8,
      0,
      0,
    >>)
  <<report:bits, "Z", 5:32, "I">>
}
