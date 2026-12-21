//// Public calls must send original SQL to PostgreSQL, keep separate
//// prepared statements and give OpenTelemetry only the redacted text.

import dream_postgres/boot_check.{query_check, validate_queries}
import dream_postgres/codec.{field, int, text}
import dream_postgres/config.{add_secret_text, set_pool_size}
import dream_postgres/copy.{run_copy_from, run_copy_to}
import dream_postgres/pool.{start_pool, stop_pool}
import dream_postgres/query.{one, query, run_sql}
import dream_postgres/row.{single}
import dream_postgres/table.{table}
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import driver/servers.{first_driver_server}
import driver/test_tracer.{
  type RecordedSpan, install_test_tracer, record_spans_here, spans_now,
}
import fixtures/server_pools.{config}
import gleam/list.{filter_map, key_find, map}
import gleam/result.{map_error, try}
import gleam/string.{inspect}

const secret_sql = "SELECT 'span-text-secret'"

const hidden_sql = "SELECT ?"

/// Exercise both statement lookups, simple SQL and both directions of COPY.
pub fn tests() -> TestSuite {
  describe("the span text of a statement", [
    check_spans("is the query text of the span of a run", read_twice, [
      #(Error(Nil), hidden_sql),
      #(Ok("SELECT"), hidden_sql),
      #(Error(Nil), hidden_sql),
      #(Ok("SELECT"), hidden_sql),
    ]),
    it("leaves the real SQL to the server in a run", fn() {
      // Act
      let result = with_session(read_secret)

      // Assert
      result
      |> should
      |> be_ok
      |> be_equal("span-text-secret")
      |> or_fail_with("Expected the original literal")
    }),
    check_spans("is the query text of the span of a prepare", read_secret, [
      #(Error(Nil), hidden_sql),
      #(Ok("SELECT"), hidden_sql),
    ]),
    check_spans(
      "is the query text of the span of a fresh description",
      check_secret,
      [#(Error(Nil), hidden_sql)],
    ),
    it("omits unmatched literals from a simple query span", fn() {
      // Act
      let result = with_session(read_simple)

      // Assert
      result
      |> should
      |> be_ok
      |> be_equal([#(Ok("SELECT"), Error(Nil))])
      |> or_fail_with("Expected the operation and no simple query text")
    }),
    check_spans(
      "is the query text of the span of a simple query",
      run_sql(secret_sql, _),
      [#(Ok("SELECT"), hidden_sql)],
    ),
    check_spans("is the query text of the span of a COPY TO", read_copy, [
      #(Error(Nil), hidden_sql),
      #(Ok("COPY"), "COPY (SELECT ?) TO STDOUT (FORMAT binary)"),
    ]),
    check_spans("is the query text of the span of a COPY FROM", write_copy, [
      #(Error(Nil), "SELECT \"n\" FROM \"?\""),
      #(Ok("COPY"), "COPY \"?\" (\"n\") FROM STDIN (FORMAT binary)"),
    ]),
    it("keys the statement cache by the real SQL", fn() {
      // Act
      let result = with_session(read_keys)

      // Assert
      result
      |> should
      |> be_ok
      |> be_equal(#("span-text-secret", "second-secret", 2))
      |> or_fail_with(
        "Expected distinct SQL and results for two identical span texts",
      )
    }),
  ])
}

fn check_spans(name, operation, expected) {
  it(name, fn() {
    // Act
    let result = with_session(read_spans(operation, _))

    // Assert
    result
    |> should
    |> be_ok
    |> be_equal(expected)
    |> or_fail_with("Expected the redacted query text in each span")
  })
}

fn with_session(run) {
  use pool <- try(
    config(first_driver_server.port)
    |> set_pool_size(1)
    |> add_secret_text("'span-text-secret'", with: "?")
    |> add_secret_text("'second-secret'", with: "?")
    |> add_secret_text("span_text_rows", with: "?")
    |> start_pool
    |> map_error(inspect),
  )
  let result = after_setup(run, pool)
  stop_pool(pool)
  result
}

fn after_setup(run, pool) {
  use Nil <- try(
    run_sql("CREATE TEMP TABLE span_text_rows (n int)", pool)
    |> map_error(inspect),
  )
  run(pool) |> map_error(inspect)
}

fn read_spans(run, pool) {
  install_test_tracer()
  record_spans_here()
  use _outcome <- try(run(pool))
  Ok(filter_map(spans_now(), query_text))
}

fn query_text(span: RecordedSpan) {
  use text <- try(key_find(span.attributes, "db.query.text"))
  Ok(#(key_find(span.attributes, "db.operation.name"), text))
}

fn read_simple(pool) {
  install_test_tracer()
  record_spans_here()
  use Nil <- try(run_sql("SELECT 'unmatched-sample'", pool))
  Ok(map(spans_now(), read_attributes))
}

fn read_attributes(span: RecordedSpan) {
  #(
    key_find(span.attributes, "db.operation.name"),
    key_find(span.attributes, "db.query.text"),
  )
}

fn read_secret(pool) {
  one(query(secret_sql), single(text), pool)
}

fn read_twice(pool) {
  use _first <- try(read_secret(pool))
  read_secret(pool)
}

fn check_secret(pool) {
  validate_queries([[query_check(query(secret_sql), single(text))]], pool)
}

fn read_copy(pool) {
  run_copy_to(
    query(secret_sql),
    pool,
    read: single(text),
    from: [],
    with: append_row,
  )
}

fn append_row(rows, value) {
  [value, ..rows]
}

fn write_copy(pool) {
  run_copy_from(
    pool,
    into: table("span_text_rows"),
    columns: ["n"],
    rows: [1, 2, 3],
    write: write_row,
  )
}

fn write_row(n) {
  [field(int, n)]
}

fn read_keys(pool) {
  use first <- try(read_secret(pool))
  use second <- try(one(query("SELECT 'second-secret'"), single(text), pool))
  use count <- try(one(
    query(
      "SELECT count(*)::int FROM pg_prepared_statements WHERE statement IN ($$SELECT 'span-text-secret'$$,$$SELECT 'second-secret'$$)",
    ),
    single(int),
    pool,
  ))
  Ok(#(first, second, count))
}
