//// COPY failures over the public client. Use a wire peer for early replies
//// and a temporary table for the real server's response to CopyFail.

import dream_errors.{type Error, get_cause}
import dream_postgres/codec.{field, int}
import dream_postgres/config.{
  TimeoutAfter, set_cancel_timeout, set_query_timeout,
}
import dream_postgres/copy.{run_copy_from, run_copy_to}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{add_connection_interceptor, run_with_connection}
import dream_postgres/query.{parameter, query, run_sql}
import dream_postgres/raw.{StatementDescription}
import dream_postgres/row.{single}
import dream_postgres/table.{table}
import driver/proxy.{CopyReply}
import fixtures/column_description.{new}
import fixtures/interceptors.{append_to_sql}
import fixtures/query_peer.{describe_statement, run_configured, run_script}
import gleam/erlang/process.{sleep}
import gleam/result.{flatten, map_error, try}
import gleam/string.{inspect}

const ready = <<"1", 4:32, "2", 4:32, "G", 9:32, 1, 1:16, 1:16>>

/// Finish COPY before receiving even the first data chunk.
pub fn read_closed_copy() {
  run_peer(<<ready:bits, "C", 11:32, "COPY 0", 0, "Z", 5:32, "I">>, fields)
}

/// Leave the initial request unanswered until the deadline passes.
pub fn read_copy_timeout() {
  run_peer(<<>>, fields)
}

/// Keep the second row in the producer past the COPY deadline.
pub fn read_chunk_timeout() {
  run_peer(ready, write_slowly)
}

/// Only the SQL sent after target discovery contains the zero byte.
pub fn read_invalid_copy() {
  use answer <- try(run_script([description()], write_invalid))
  read_failure(answer)
}

/// Test a real producer failure after COPY has started.
pub fn read_failed_producer() {
  use reply <- try(run_script([], write_on_held))
  use answer <- try(reply |> map_error(inspect) |> flatten)
  read_failure(answer)
}

/// Query parameters are rejected before the client starts the stream.
pub fn read_bound_copy() {
  let request = query("SELECT $1::int4") |> parameter(int, 1)
  use answer <- try(
    run_script([], run_copy_to(
      request,
      _,
      read: single(int),
      from: 0,
      with: sum,
    )),
  )
  read_failure(answer)
}

fn sum(left, right) {
  left + right
}

fn description() {
  describe_statement(StatementDescription([], [new("id", 23)]))
}

fn run_peer(response, write) {
  use answer <- try(
    run_configured(short_wait, [description(), CopyReply(response)], write_rows(
      _,
      [1, 2],
      write,
    )),
  )
  read_failure(answer)
}

fn short_wait(settings) {
  settings |> set_query_timeout(TimeoutAfter(300)) |> set_cancel_timeout(150)
}

fn write_invalid(pool) {
  let target =
    add_connection_interceptor(pool, using: append_to_sql("\u{0000}"))
  write_rows(target, [1], fields)
}

fn write_on_held(pool) {
  run_with_connection(pool, run: write_out_of_range)
}

fn write_out_of_range(held) {
  use Nil <- try(
    run_sql("CREATE TEMP TABLE interrupted_copy (id int4)", held)
    |> map_error(inspect),
  )
  Ok(write_rows(held, [1, 3_000_000_000], fields))
}

fn write_rows(pool, rows, write) {
  run_copy_from(
    pool,
    into: table("interrupted_copy"),
    columns: ["id"],
    rows:,
    write:,
  )
}

fn fields(value) {
  [field(int, value)]
}

fn write_slowly(value) {
  case value {
    2 -> sleep(600)
    _ -> Nil
  }
  fields(value)
}

fn read_failure(answer: Result(a, Error(PostgresError))) {
  case answer {
    Error(failure) -> Ok(get_cause(failure).reason)
    Ok(value) -> Error("Unexpected COPY result " <> inspect(value))
  }
}
