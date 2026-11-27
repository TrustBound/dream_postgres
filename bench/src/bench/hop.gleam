//// The hop measure: what one message hop to the connection process costs.
////
//// Measure 1 times `connection.transaction_status`, which reads the state
//// of the connection process and does no I/O, 1,000,000 times from one
//// caller, then 1,000,000 times again while a second caller keeps the
//// process busy with `SELECT 1`.
////
//// Measure 2 times `SELECT 1` on one connection with no pool, 1,000,000
//// times on each stack. The new stack runs it on a connection of its own.
//// The old stack runs it inside `pog.transaction` on a pool of 1, which
//// holds one pgo connection for the whole loop, so no call goes through
//// the pool's checkout. Both run inside one transaction that is rolled
//// back.

import bench/histogram.{
  type Histogram, FractionOutOfRange, HistogramEmpty, merge as merge_histograms,
  new as new_histogram, percentile, record,
}
import bench/new_stack.{script_error_label}
import bench/old_stack.{query_error_label, start_old_pool, stop_old_pool}
import bench/settings.{
  type ServerSettings, type SettingsError, bench_server, connection_config,
}
import dream_postgres/driver/connection.{
  type ConnectError, type Connection, run, run_script, start as start_connection,
  statement, stop as stop_connection, transaction_status,
}
import gleam/erlang/process.{
  type Subject, new_name, new_subject, receive, send, spawn,
}
import gleam/int.{max, to_float}
import gleam/io.{println}
import gleam/json.{type Json, object}
import gleam/option.{None}
import gleam/otp/actor.{type StartError}
import gleam/result.{map_error, try}
import gleam/string.{inspect}
import pog.{TransactionQueryError, TransactionRolledBack}
import simplifile.{type FileError, write}

/// The number of calls of each measure.
pub const call_count = 1_000_000

/// The timing of a loop of calls.
pub type CallTiming {
  CallTiming(
    calls: Int,
    failures: Int,
    total_nanoseconds: Int,
    latency_nanoseconds: Histogram,
  )
}

/// The results of both measures.
pub type HopResults {
  HopResults(
    transaction_status_idle: CallTiming,
    transaction_status_busy: CallTiming,
    /// The `SELECT 1` of the second caller during the busy loop.
    busy_queries: Int,
    /// The ones of them that failed.
    busy_failures: Int,
    select_one_new: Result(CallTiming, String),
    select_one_old: Result(CallTiming, String),
  )
}

/// Why the hop measure stopped.
pub type HopError {
  HopSettingsRefused(error: SettingsError)
  HopNotConnected(error: ConnectError)
  BusyCallerDidNotStart
  BusyCallerDidNotStop
  HopResultsUnwritable(path: String, error: FileError)
}

type BusyMessage {
  StopBusy(reply: Subject(#(Int, Int)))
}

@external(erlang, "bench_ffi", "monotonic_nanoseconds")
fn monotonic_nanoseconds() -> Int

/// Runs both measures and writes the results as JSON.
///
/// ## Parameters
///
/// - `results_path`: the results file
///
/// ## Returns
///
/// - `Ok(HopResults)`: the timings
/// - `Error(HopError)`: a measure could not run
pub fn run_hop(results_path: String) -> Result(HopResults, HopError) {
  let server = bench_server()
  use connection <- try(start_hop_connection(server, "dream_postgres_bench_hop"))
  let outcome = {
    let idle = time_calls(call_count, fn() { transaction_status(connection) })
    use #(busy, #(busy_queries, busy_failures)) <- try(time_while_busy(
      connection,
    ))
    let select_one_new = time_new_select_one(connection)
    let select_one_old = time_old_select_one(server)
    let results =
      HopResults(
        transaction_status_idle: idle,
        transaction_status_busy: busy,
        busy_queries:,
        busy_failures:,
        select_one_new:,
        select_one_old:,
      )
    println(json.to_string(results_to_json(results)))
    use Nil <- try(
      write(
        to: results_path,
        contents: json.to_string(results_to_json(results)),
      )
      |> map_error(HopResultsUnwritable(results_path, _)),
    )
    Ok(results)
  }
  stop_connection(connection)
  outcome
}

fn start_hop_connection(
  server: ServerSettings,
  application_name: String,
) -> Result(Connection, HopError) {
  use config <- try(
    connection_config(server, application_name, None)
    |> map_error(HopSettingsRefused),
  )
  start_connection(config) |> map_error(HopNotConnected)
}

/// Times a loop of calls, one after the other, each on its own.
///
/// ## Parameters
///
/// - `count`: the number of calls
/// - `call`: one call
///
/// ## Returns
///
/// The number of calls and failures, the total time, and the histogram
/// of each call's time in nanoseconds.
pub fn time_calls(count: Int, call: fn() -> Result(a, e)) -> CallTiming {
  let started = monotonic_nanoseconds()
  let #(failures, latency) = call_loop(count, call, 0, new_histogram())
  CallTiming(
    calls: count,
    failures:,
    total_nanoseconds: monotonic_nanoseconds() - started,
    latency_nanoseconds: latency,
  )
}

fn call_loop(
  remaining: Int,
  call: fn() -> Result(a, e),
  failures: Int,
  latency: Histogram,
) -> #(Int, Histogram) {
  case remaining < 1 {
    True -> #(failures, latency)
    False -> {
      let started = monotonic_nanoseconds()
      let outcome = call()
      let latency = record(latency, monotonic_nanoseconds() - started)
      call_loop(remaining - 1, call, failures + failure_count(outcome), latency)
    }
  }
}

fn failure_count(outcome: Result(a, e)) -> Int {
  case outcome {
    Ok(_value) -> 0
    Error(_error) -> 1
  }
}

fn time_while_busy(
  connection: Connection,
) -> Result(#(CallTiming, #(Int, Int)), HopError) {
  let ready = new_subject()
  spawn(fn() {
    let control = new_subject()
    send(ready, control)
    busy_loop(connection, control, 0, 0)
  })
  use control <- try(receive(ready, 5000) |> map_error(busy_did_not_start))
  let timing = time_calls(call_count, fn() { transaction_status(connection) })
  let reply = new_subject()
  send(control, StopBusy(reply))
  use busy_counts <- try(receive(reply, 30_000) |> map_error(busy_did_not_stop))
  Ok(#(timing, busy_counts))
}

fn busy_did_not_start(_timeout: Nil) -> HopError {
  BusyCallerDidNotStart
}

fn busy_did_not_stop(_timeout: Nil) -> HopError {
  BusyCallerDidNotStop
}

fn busy_loop(
  connection: Connection,
  control: Subject(BusyMessage),
  queries: Int,
  failures: Int,
) -> Nil {
  case receive(control, 0) {
    Ok(StopBusy(reply:)) -> send(reply, #(queries, failures))
    Error(Nil) -> {
      let outcome = run(connection, statement("SELECT 1"), [], [], 5000)
      busy_loop(
        connection,
        control,
        queries + 1,
        failures + failure_count(outcome),
      )
    }
  }
}

fn time_new_select_one(connection: Connection) -> Result(CallTiming, String) {
  use _begun <- try(
    run_script(connection, statement("BEGIN"), 5000)
    |> map_error(fn(error) { "BEGIN: " <> script_error_label(error) }),
  )
  let timing =
    time_calls(call_count, fn() {
      run(connection, statement("SELECT 1"), [], [], 5000)
    })
  use _rolled_back <- try(
    run_script(connection, statement("ROLLBACK"), 5000)
    |> map_error(fn(error) { "ROLLBACK: " <> script_error_label(error) }),
  )
  Ok(timing)
}

fn time_old_select_one(server: ServerSettings) -> Result(CallTiming, String) {
  use pool <- try(
    start_old_pool(
      server,
      new_name("dream_postgres_bench_hop_pool"),
      1,
      "dream_postgres_bench_hop_old",
    )
    |> map_error(start_error_text),
  )
  let timing =
    old_chunks(
      pool.connection,
      call_count / old_chunk_calls,
      CallTiming(
        calls: 0,
        failures: 0,
        total_nanoseconds: 0,
        latency_nanoseconds: new_histogram(),
      ),
    )
  stop_old_pool(pool)
  timing
}

/// The calls of one transaction of the old stack. One transaction of all
/// the calls ended in pog's QueryTimeout, so the old stack runs them in
/// transactions of this many calls, with one checkout each.
const old_chunk_calls = 10_000

fn old_chunks(
  pool: pog.Connection,
  remaining: Int,
  timing: CallTiming,
) -> Result(CallTiming, String) {
  case remaining < 1 {
    True -> Ok(timing)
    False -> {
      use chunk <- try(old_chunk(pool))
      old_chunks(pool, remaining - 1, add_timing(timing, chunk))
    }
  }
}

fn old_chunk(pool: pog.Connection) -> Result(CallTiming, String) {
  let transaction =
    pog.transaction(pool, fn(held) {
      Error(
        time_calls(old_chunk_calls, fn() {
          pog.query("SELECT 1") |> pog.execute(on: held)
        }),
      )
    })
  case transaction {
    Error(TransactionRolledBack(timing)) -> Ok(timing)
    Ok(timing) -> Ok(timing)
    Error(TransactionQueryError(error)) ->
      Error("transaction: " <> query_error_label(error))
  }
}

fn add_timing(sum: CallTiming, chunk: CallTiming) -> CallTiming {
  CallTiming(
    calls: sum.calls + chunk.calls,
    failures: sum.failures + chunk.failures,
    total_nanoseconds: sum.total_nanoseconds + chunk.total_nanoseconds,
    latency_nanoseconds: merge_histograms(
      sum.latency_nanoseconds,
      chunk.latency_nanoseconds,
    ),
  )
}

fn start_error_text(error: StartError) -> String {
  inspect(error)
}

// Results ---------------------------------------------------------------------

fn results_to_json(results: HopResults) -> Json {
  object([
    #("transaction_status_idle", timing_json(results.transaction_status_idle)),
    #("transaction_status_busy", timing_json(results.transaction_status_busy)),
    #("busy_queries", json.int(results.busy_queries)),
    #("busy_failures", json.int(results.busy_failures)),
    #("select_one_new", result_timing_json(results.select_one_new)),
    #("select_one_old", result_timing_json(results.select_one_old)),
  ])
}

fn result_timing_json(timing: Result(CallTiming, String)) -> Json {
  case timing {
    Ok(timing) -> timing_json(timing)
    Error(text) -> object([#("failed", json.string(text))])
  }
}

fn timing_json(timing: CallTiming) -> Json {
  object([
    #("calls", json.int(timing.calls)),
    #("failures", json.int(timing.failures)),
    #("total_nanoseconds", json.int(timing.total_nanoseconds)),
    #(
      "mean_nanoseconds",
      json.float(
        to_float(timing.total_nanoseconds) /. to_float(max(timing.calls, 1)),
      ),
    ),
    #("p50_nanoseconds", percentile_json(timing.latency_nanoseconds, 0.5)),
    #("p95_nanoseconds", percentile_json(timing.latency_nanoseconds, 0.95)),
    #("p99_nanoseconds", percentile_json(timing.latency_nanoseconds, 0.99)),
  ])
}

fn percentile_json(latency: Histogram, fraction: Float) -> Json {
  case percentile(latency, fraction) {
    Ok(value) -> json.int(value)
    Error(HistogramEmpty) | Error(FractionOutOfRange(..)) -> json.null()
  }
}
