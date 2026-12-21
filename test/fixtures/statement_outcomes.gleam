//// Observe execution deadlines and re-preparation over the public client.
//// The proxy checks actual parameter formats after a stale plan is retried.

import dream_errors.{type Error, get_cause}
import dream_postgres/codec.{bytea, custom, int}
import dream_postgres/config.{
  CacheStatements, NoStatementCache, TimeoutAfter, set_cancel_timeout,
  set_query_timeout, set_statement_cache,
}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{run_with_connection}
import dream_postgres/query.{affected, all, one, parameter, query}
import dream_postgres/raw.{Binary, ParameterDescription, StatementDescription}
import dream_postgres/row.{single}
import driver/proxy.{Execute, Prepare}
import fixtures/column_description.{new}
import fixtures/posts.{reader, statement}
import fixtures/query_peer.{
  cancel_request, check_bind, describe_statement, reject_stale_binding,
  run_configured, run_script,
}
import gleam/bit_array.{concat}
import gleam/erlang/process.{sleep}
import gleam/int.{parse, to_string}
import gleam/list.{fold, repeat}
import gleam/result.{flatten, map_error, replace_error, try}
import gleam/string.{inspect}

/// Spend the query's time budget in a user encoder after Prepare. With no
/// deadline the same binding completes and the server returns the value.
pub fn read_slow_parameter(timeout) {
  let codec =
    custom(
      type_name: "int4",
      to_text: write_slowly,
      from_text: read_integer,
      placeholder: 0,
    )
  let request = query("SELECT $1::int4") |> parameter(codec, 17)
  use result <- try(
    run_configured(set_query_timeout(_, timeout), [], one(
      request,
      single(int),
      _,
    )),
  )
  result |> map_error(get_cause) |> map_error(fn(cause) { cause.reason }) |> Ok
}

/// Confirm PostgreSQL cancellation at Bind, then check the typed cause.
pub fn read_cancellation() {
  read_result([describe_statement(statement()), cancel_request(66)])
}

/// Stall the response after Bind. No server report confirms cancellation.
pub fn read_stalled_query() {
  let steps = [describe_statement(statement()), Execute(<<>>)]
  use result <- try(
    run_configured(short_wait, steps, all(posts.query(), reader(), _)),
  )
  failure(result)
}

/// Require the second Bind to carry an int8 in place of the stale int4.
pub fn read_new_binding() {
  let steps = [
    describe_statement(description(23)),
    reject_stale_binding(<<1:16, 1:16, 1:16, 4:32, 7:32, 1:16, 1:16>>),
    describe_statement(description(20)),
    check_bind(<<1:16, 1:16, 1:16, 8:32, 7:64, 1:16, 1:16>>, [
      [Binary(<<9:32>>)],
    ]),
  ]
  run_script(steps, all(posts.query(), single(int), _))
}

/// Force a fresh Parse during a run and return the server's refusal.
pub fn read_failed_reprepare(response) {
  read_result([
    describe_statement(statement()),
    reject_stale_binding(<<1:16, 1:16, 1:16, 4:32, 7:32, 2:16, 1:16, 1:16>>),
    Prepare(response),
  ])
}

/// A second change must stop the operation instead of replaying it forever.
pub fn read_repeated_change() {
  read_result([
    describe_statement(statement()),
    reject_stale_binding(<<1:16, 1:16, 1:16, 4:32, 7:32, 2:16, 1:16, 1:16>>),
    describe_statement(
      StatementDescription(..statement(), parameters: [ParameterDescription(20)]),
    ),
    reject_stale_binding(<<1:16, 1:16, 1:16, 8:32, 7:64, 2:16, 1:16, 1:16>>),
    describe_statement(statement()),
  ])
}

/// The peer describes an unnamed statement with 1024 bytea parameters.
/// Bind includes the length, two terminated names, three 16-bit counts, and
/// six bytes per cell (format and size). Share one buffer and shorten
/// the last parameter by exactly that overhead.
pub fn read_oversized_binding(cached) {
  let count = 1024
  // Named Bind includes the statement name before its zero terminator.
  let #(cache, name_bytes) = case cached {
    True -> #(CacheStatements(32), 16)
    False -> #(NoStatementCache, 0)
  }
  let overhead = 12 + name_bytes + 6 * count
  let size = 2_097_152
  let block = <<0:size(size * 8)>>
  let tail = <<0:size({ size - overhead } * 8)>>
  let request =
    repeat(block, count - 1)
    |> fold(query("SELECT 1"), fn(request, block) {
      parameter(request, bytea, block)
    })
    |> parameter(bytea, tail)
  let description =
    StatementDescription(
      parameters: repeat(ParameterDescription(17), count),
      columns: [],
    )
  let steps = [describe_statement(description)]
  use answer <- try(
    run_configured(set_statement_cache(_, cache), steps, check_binding(
      request,
      _,
    )),
  )
  answer
}

/// Prove that the client's count and all formats survive the unsigned
/// 16-bit boundary. The peer describes a parameter for every value.
pub fn check_input_count(count) {
  let fields = StatementDescription(repeat(ParameterDescription(23), count), [])
  let request =
    repeat(7, count)
    |> fold(query("SELECT 1"), fn(request, value) {
      parameter(request, int, value)
    })
  let codes = concat(repeat(<<1:16>>, count))
  let values = concat(repeat(<<4:32, 7:32>>, count))
  let expected = <<count:16, codes:bits, count:16, values:bits, 0:16>>
  run_count(fields, request, expected)
}

/// All columns are text for affected. Check the full output list on Bind.
pub fn check_output_count(count) {
  let fields = StatementDescription([], repeat(new("n", 23), count))
  let expected = <<0:16, 0:16, count:16, 0:size(count * 16)>>
  run_count(fields, query("SELECT 1"), expected)
}

/// PostgreSQL cannot describe 65,536 parameters in one statement.
/// Refuse a mismatched request before any parameter count could wrap.
pub fn read_excess_parameters() {
  let request =
    repeat(7, 65_536)
    |> fold(query("SELECT 1"), fn(request, value) {
      parameter(request, int, value)
    })
  let response = describe_statement(StatementDescription([], []))
  use answer <- try(run_script([response], affected(request, _)))
  failure(answer)
}

fn run_count(fields, request, expected) {
  let steps = [describe_statement(fields), check_bind(expected, [])]
  use answer <- try(
    run_configured(set_query_timeout(_, TimeoutAfter(5000)), steps, affected(
      request,
      _,
    )),
  )
  map_error(answer, inspect)
}

fn check_binding(request, pool) {
  run_with_connection(pool, run: check_held(request, _))
  |> map_error(inspect)
  |> flatten
}

fn check_held(request, held) {
  use reason <- try(failure(affected(request, held)))
  case one(query("SELECT 42::int4"), single(int), held) {
    Ok(42) -> Ok(reason)
    other ->
      Error("The same session could not run the next query: " <> inspect(other))
  }
}

fn write_slowly(value) {
  sleep(450)
  to_string(value)
}

fn read_integer(value) {
  parse(value) |> replace_error("Expected an int4, got " <> value)
}

fn short_wait(config) {
  config |> set_query_timeout(TimeoutAfter(300)) |> set_cancel_timeout(250)
}

fn description(oid) {
  StatementDescription(parameters: [ParameterDescription(oid)], columns: [
    new("id", 23),
  ])
}

fn read_result(steps) {
  use result <- try(run_script(steps, all(posts.query(), reader(), _)))
  failure(result)
}

fn failure(result: Result(a, Error(PostgresError))) {
  case result {
    Error(error) -> Ok(get_cause(error).reason)
    Ok(_) -> Error("A rejected statement unexpectedly ran")
  }
}
