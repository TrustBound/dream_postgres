//// Exercise both binary COPY directions on a held public connection.
//// All tables are temporary and belong to a single test session.

import dream_errors.{type Error, get_cause}
import dream_postgres/codec.{bytea, field, int, text}
import dream_postgres/config.{
  NoTimeout, TimeoutAfter, set_pool_size, set_query_timeout,
}
import dream_postgres/copy.{run_copy_from, run_copy_to}
import dream_postgres/error.{
  type PostgresError, EncodeFailed, Server, UnexpectedNull,
}
import dream_postgres/pool.{run_with_connection, start_pool, stop_pool}
import dream_postgres/query.{one, query, run_sql}
import dream_postgres/row.{column, row, single}
import dream_postgres/sql_state.{sql_state_to_string}
import dream_postgres/table.{table}
import driver/servers.{first_driver_server}
import fixtures/copy_users.{id_fields, ids}
import fixtures/pool_faults.{run_observed_session}
import fixtures/server_pools.{config}
import gleam/bit_array.{byte_size, from_string}
import gleam/erlang/process.{type Pid, self}
import gleam/int.{max}
import gleam/list.{prepend, reverse}
import gleam/result.{flatten, map, map_error, try}
import gleam/string.{inspect}

/// Peak process and queue sizes while rows are in flight.
pub type MemoryPeak {
  /// Bytes retained by the session and caller and messages at the session.
  MemoryPeak(connection: Int, queue: Int, caller: Int)
}

const create = "CREATE TEMP TABLE loaded (id int4 CHECK (id > 0))"

const values_sql = "SELECT id FROM loaded ORDER BY id"

const empty = MemoryPeak(0, 0, 0)

/// Capture the count and contents on the same connection.
pub fn store_rows(port, timed, rows) {
  use held <- run_session(port, timed, _)
  use count <- try(store(held, rows) |> map_error(inspect))
  use contents <- try(read_rows(held))
  Ok(#(count, contents))
}

/// A four-million-byte text value spans multiple socket reads.
pub fn read_large_row(port) {
  use held <- run_session(port, True, _)
  run_copy_to(
    query("SELECT repeat('x', 4000000)"),
    held,
    read: single(text),
    from: [],
    with: collect_size,
  )
  |> map_error(inspect)
}

/// Quoting, an embedded newline, a tab and a comma must survive unchanged.
pub fn read_special_text(port) {
  use held <- run_session(port, True, _)
  use Nil <- try(
    run_sql("CREATE TEMP TABLE quoted (i int4, t text)", held)
    |> map_error(inspect),
  )
  use count <- try(
    run_copy_from(
      held,
      into: table("quoted"),
      columns: ["i", "t"],
      rows: [#(1, "a,\t\nb"), #(2, "\"quotes\"")],
      write: write_text,
    )
    |> map_error(inspect),
  )
  use values <- try(
    run_copy_to(
      query("SELECT i,t FROM quoted ORDER BY i"),
      held,
      read: read_pair(),
      from: [],
      with: prepend,
    )
    |> map_error(inspect),
  )
  Ok(#(count, reverse(values)))
}

/// The public client always chooses binary COPY. Check zero bytes and
/// arbitrary octets separately from text encoding.
pub fn read_binary(port, bytes) {
  use held <- run_session(port, True, _)
  use Nil <- try(
    run_sql("CREATE TEMP TABLE payload (data bytea)", held)
    |> map_error(inspect),
  )
  use count <- try(
    run_copy_from(
      held,
      into: table("payload"),
      columns: ["data"],
      rows: [bytes],
      write: write_bytes,
    )
    |> map_error(inspect),
  )
  use values <- try(
    run_copy_to(
      query("SELECT data FROM payload"),
      held,
      read: single(bytea),
      from: [],
      with: prepend,
    )
    |> map_error(inspect),
  )
  Ok(#(count, values))
}

/// Observe commit and rollback through the contents of the temporary table.
pub fn read_completed(port, ending) {
  use held <- run_session(port, True, _)
  use Nil <- try(run_sql("BEGIN", held) |> map_error(inspect))
  use count <- try(store(held, [1, 2, 3]) |> map_error(inspect))
  use Nil <- try(run_sql(ending, held) |> map_error(inspect))
  use contents <- try(read_rows(held))
  Ok(#(count, contents))
}

/// A late producer or server failure must leave the table unchanged.
pub fn read_failed_rows(port, rows) {
  use held <- run_session(port, True, _)
  use fault <- try(read_fault(store(held, rows)))
  use remaining <- try(read_rows(held))
  Ok(#(fault, remaining))
}

/// A producer error sends CopyFail and aborts a transaction.
pub fn read_aborted(port) {
  use held <- run_session(port, True, _)
  use Nil <- try(run_sql("BEGIN", held) |> map_error(inspect))
  use cause <- try(read_fault(store(held, [1, 3_000_000_000])))
  use code <- try(read_fault(run_sql("SELECT 1", held)))
  use Nil <- try(run_sql("ROLLBACK", held) |> map_error(inspect))
  use contents <- try(read_rows(held))
  Ok(#(cause, code, contents))
}

/// A non-nullable reader fails on row two. The server still completes
/// the statement and the transaction can continue on this backend.
pub fn read_drain(port) {
  use held <- run_session(port, True, _)
  use Nil <- try(run_sql("BEGIN", held) |> map_error(inspect))
  let result =
    run_copy_to(
      query("SELECT NULLIF(n, 2) FROM generate_series(1, 5000) n"),
      held,
      read: single(int),
      from: [],
      with: prepend,
    )
  use cause <- try(read_fault(result))
  use answer <- try(
    one(query("SELECT 42"), single(int), held) |> map_error(inspect),
  )
  use Nil <- try(run_sql("COMMIT", held) |> map_error(inspect))
  Ok(#(cause, answer))
}

/// An absent target fails discovery before a stream starts.
pub fn read_missing_table(port) {
  use held <- run_session(port, True, _)
  read_fault(run_copy_from(
    held,
    into: table("missing_copy_target"),
    columns: ["id"],
    rows: [1],
    write: id_fields,
  ))
}

/// Sample one million imported or exported rows using the original memory
/// and queue bounds. The writer accepts a list, so the application submits
/// a thousand bounded batches and verifies the aggregate with PostgreSQL.
pub fn read_memory(importing) {
  let settings =
    config(first_driver_server.port) |> set_query_timeout(TimeoutAfter(60_000))
  use held, session <- run_observed_session(settings, _)
  // Finish reclaiming the one-time catalog and pool setup before measuring.
  // Neither process is forced to collect during the transfer.
  let _session_ready = collect_setup(session)
  let _caller_ready = collect_setup(self())
  case importing {
    True -> load_batches(held, session)
    False -> read_million(held, session)
  }
}

/// A DOWN from an unrelated process must not interrupt an active COPY.
pub fn read_stray_signal() {
  use held, session <- run_observed_session(config(first_driver_server.port), _)
  use Nil <- try(run_sql(create, held) |> map_error(inspect))
  run_copy_from(
    held,
    into: table("loaded"),
    columns: ["id"],
    rows: [1, 2],
    write: write_signalled(session, _),
  )
  |> map_error(inspect)
}

fn write_signalled(session, value) {
  send_stray_down(session)
  id_fields(value)
}

@external(erlang, "driver_copy_test_ffi", "send_stray_down")
fn send_stray_down(pid: Pid) -> Nil

fn run_session(port, timed, run) {
  let timeout = case timed {
    True -> TimeoutAfter(5000)
    False -> NoTimeout
  }
  use pool <- try(
    config(port)
    |> set_pool_size(1)
    |> set_query_timeout(timeout)
    |> start_pool
    |> map_error(inspect),
  )
  let result = run_with_connection(pool, run: with_table(run, _))
  stop_pool(pool)
  result |> map_error(inspect) |> flatten
}

fn with_table(run, held) {
  use Nil <- try(run_sql(create, held) |> map_error(inspect))
  run(held)
}

fn store(held, rows) {
  run_copy_from(
    held,
    into: table("loaded"),
    columns: ["id"],
    rows:,
    write: id_fields,
  )
}

fn read_rows(held) {
  use values <- try(
    run_copy_to(
      query(values_sql),
      held,
      read: single(int),
      from: [],
      with: prepend,
    )
    |> map_error(inspect),
  )
  Ok(reverse(values))
}

fn write_text(pair: #(Int, String)) {
  [field(int, pair.0), field(text, pair.1)]
}

fn read_pair() {
  use i <- column(int)
  use t <- column(text)
  row(#(i, t))
}

fn write_bytes(value) {
  [field(bytea, value)]
}

fn collect_size(sizes, value) {
  [byte_size(from_string(value)), ..sizes]
}

fn read_fault(result: Result(a, Error(PostgresError))) {
  case result {
    Ok(_) -> Error("The COPY operation unexpectedly succeeded")
    Error(problem) -> classify(get_cause(problem).reason)
  }
}

fn classify(reason) {
  case reason {
    Server(error) -> Ok(sql_state_to_string(error.sql_state))
    EncodeFailed(position: 1, ..) -> Ok("encode")
    UnexpectedNull(position: 1, ..) -> Ok("null")
    other -> Error(inspect(other))
  }
}

fn load_batches(held, session) {
  use Nil <- try(run_sql(create, held) |> map_error(inspect))
  use peak <- try(write_batches(held, session, ids(1000), 1000, empty))
  use count <- try(
    one(query("SELECT count(*)::int4 FROM loaded"), single(int), held)
    |> map_error(inspect),
  )
  Ok(#(count, peak))
}

fn write_batches(held, session, rows, left, peak) {
  case left {
    0 -> Ok(peak)
    _ -> write_batch(held, session, rows, left, peak)
  }
}

fn write_batch(held, session, rows, left, peak) {
  use count <- try(store(held, rows) |> map_error(inspect))
  use sampled <- try(sample_every(peak, left, 10, session))
  case count {
    1000 -> write_batches(held, session, rows, left - 1, sampled)
    _ -> Error("The server returned a short COPY count")
  }
}

fn read_million(held, session) {
  use result <- try(
    run_copy_to(
      query("SELECT n, 'some text'::text FROM generate_series(1,1000000) n"),
      held,
      read: read_pair(),
      from: Ok(#(0, empty)),
      with: fn(total, pair) { count_and_sample(session, total, pair) },
    )
    |> map_error(inspect),
  )
  result
}

fn count_and_sample(session, result, pair) {
  use #(count, peak) <- try(result)
  case pair == #(count + 1, "some text") {
    False -> Error("Unexpected value or row order in the million-row stream")
    True -> {
      use sampled <- map(sample_every(peak, count, 10_000, session))
      #(count + 1, sampled)
    }
  }
}

@external(erlang, "erlang", "garbage_collect")
fn collect_setup(pid: Pid) -> Bool

@external(erlang, "driver_copy_test_ffi", "memory_of")
fn memory_of(pid: Pid) -> Result(#(Int, Int), String)

fn sample_every(
  peak: MemoryPeak,
  number: Int,
  interval: Int,
  connection_pid: Pid,
) -> Result(MemoryPeak, String) {
  case number % interval {
    0 -> sample_memory(peak, connection_pid)
    _ -> Ok(peak)
  }
}

fn sample_memory(
  peak: MemoryPeak,
  connection_pid: Pid,
) -> Result(MemoryPeak, String) {
  use #(connection_bytes, queue) <- try(memory_of(connection_pid))
  use #(caller_bytes, _caller_queue) <- try(memory_of(self()))
  Ok(MemoryPeak(
    connection: max(peak.connection, connection_bytes),
    queue: max(peak.queue, queue),
    caller: max(peak.caller, caller_bytes),
  ))
}
