//// The replay runner: both stacks replay the same workload on the bench
//// server, with a pool of 5 and 1, 8, 32 and 64 callers. Each
//// measurement has 30 seconds of warm-up and 120 measured seconds, and
//// runs 5 times, old and new in turn.
////
//// Before each measurement the tables are emptied, as the proxy tests do
//// between tests. Each caller replays the sessions in order, from its own
//// place in the list, and starts again at the first session after the
//// last. The BEAM is sampled each second.
////
//// Each measurement is one JSON line of the results file, written as soon
//// as it ends.

import bench/histogram.{FractionOutOfRange, HistogramEmpty, buckets, percentile}
import bench/new_stack.{
  type NewStackStartError, replay_new_session, start_new_pool,
}
import bench/old_stack.{
  type OldPool, replay_old_session, start_old_pool, stop_old_pool,
}
import bench/sampler.{
  type BeamSample, type SamplerError, beam_sample, start_sampler, stop_sampler,
}
import bench/session_replay.{
  type PlannedSession, type Window, Window, plan_workload,
}
import bench/settings.{
  type ServerSettings, type SettingsError, bench_server, connection_config,
}
import bench/statistics.{type Statistics, merge_statistics, new_statistics}
import bench/workload.{type WorkloadError, read_workload}
import dream_postgres/driver/connection.{
  type ConnectError, type Connection, type ScriptError, run_script,
  start as start_connection, statement, stop as stop_connection,
}
import dream_postgres/driver/pool.{type Pool, stop as stop_new_pool}
import gleam/dict.{type Dict, to_list}
import gleam/erlang/process.{
  type Subject, new_name, new_subject, receive, send, spawn_unlinked,
}
import gleam/float.{to_string as float_to_string}
import gleam/int.{max, to_float, to_string}
import gleam/io.{println}
import gleam/json.{type Json, object}
import gleam/list.{drop, each, flat_map, length, map, try_each}
import gleam/option.{None}
import gleam/otp/actor.{type StartError}
import gleam/result.{map as map_ok, map_error, replace, try}
import gleam/string.{inspect}
import simplifile.{type FileError, append, write}

/// Empties every table of the proxy schema, as the proxy tests do between
/// tests, except the migration table of cigogne.
pub const baseline_reset_sql =
  "DO $$
DECLARE
  names text;
BEGIN
  SELECT string_agg(format('%I', tablename), ', ') INTO names
  FROM pg_tables
  WHERE schemaname = 'public' AND tablename <> 'cigogne_migrations';
  IF names IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE ' || names || ' CASCADE';
  END IF;
END
$$"

/// The settings of a replay.
pub type ReplayPlan {
  ReplayPlan(
    caller_counts: List(Int),
    runs: Int,
    warm_up_seconds: Int,
    measured_seconds: Int,
    pool_size: Int,
    /// The deadline of each request and of each hold.
    deadline_milliseconds: Int,
  )
}

/// A stack under measurement.
pub type Stack {
  /// pog over pgo.
  OldStack
  /// This repository's driver.
  NewStack
}

/// Why the pool of a measurement did not start.
pub type PoolStartFailure {
  OldPoolNotStarted(error: StartError)
  NewPoolNotStarted(error: NewStackStartError)
}

/// The result of one measurement.
pub type RunResult {
  RunMeasured(
    stack: Stack,
    callers: Int,
    run: Int,
    measured_seconds: Int,
    statistics: Statistics,
    /// The callers that did not report in time.
    callers_missing: Int,
    samples: List(BeamSample),
  )
  RunNotStarted(stack: Stack, callers: Int, run: Int, failure: PoolStartFailure)
}

/// Why a replay stopped.
pub type ReplayError {
  ReplayWorkloadUnreadable(error: WorkloadError)
  /// The workload has no session with a step to run.
  ReplayHasNoSession
  ControlSettingsRefused(error: SettingsError)
  ControlNotConnected(error: ConnectError)
  BaselineResetRefused(error: ScriptError)
  ResultsUnwritable(path: String, error: FileError)
  SamplerFailed(error: SamplerError)
}

type RunningPool {
  RunningOld(pool: OldPool)
  RunningNew(pool: Pool(Nil))
}

@external(erlang, "bench_ffi", "monotonic_nanoseconds")
fn monotonic_nanoseconds() -> Int

/// The plan of the comparison: 1, 8, 32 and 64 callers, 5 runs, 30
/// seconds of warm-up, 120 measured seconds, a pool of 5, and a deadline
/// of 5 seconds.
///
/// ## Returns
///
/// The plan.
pub fn comparison_plan() -> ReplayPlan {
  ReplayPlan(
    caller_counts: [1, 8, 32, 64],
    runs: 5,
    warm_up_seconds: 30,
    measured_seconds: 120,
    pool_size: 5,
    deadline_milliseconds: 5000,
  )
}

/// Runs every measurement of a plan and writes each result as one JSON
/// line.
///
/// ## Parameters
///
/// - `workload_path`: the workload file
/// - `results_path`: the results file, written again from empty
/// - `plan`: the plan
///
/// ## Returns
///
/// - `Ok(count)`: the number of measurements
/// - `Error(ReplayError)`: the replay stopped
pub fn run_replay(
  workload_path: String,
  results_path: String,
  plan: ReplayPlan,
) -> Result(Int, ReplayError) {
  let server = bench_server()
  use workload <- try(
    read_workload(workload_path) |> map_error(ReplayWorkloadUnreadable),
  )
  use sessions <- try(non_empty_sessions(plan_workload(workload)))
  use Nil <- try(
    write(to: results_path, contents: "")
    |> map_error(ResultsUnwritable(results_path, _)),
  )
  use control <- try(start_control(server))
  let order = measurement_order(plan)
  let outcome =
    try_each(order, fn(measurement) {
      let #(callers, run, stack) = measurement
      use Nil <- try(reset_baseline(control))
      use result <- try(measure(stack, callers, run, sessions, plan, server))
      println(summary_line(result))
      append(
        to: results_path,
        contents: json.to_string(result_to_json(result)) <> "\n",
      )
      |> map_error(ResultsUnwritable(results_path, _))
    })
  stop_connection(control)
  outcome |> replace(length(order))
}

fn non_empty_sessions(
  sessions: List(PlannedSession),
) -> Result(List(PlannedSession), ReplayError) {
  case sessions {
    [] -> Error(ReplayHasNoSession)
    _sessions -> Ok(sessions)
  }
}

/// A connection of the new stack for the resets, outside the measured
/// pools.
fn start_control(server: ServerSettings) -> Result(Connection, ReplayError) {
  use config <- try(
    connection_config(server, "dream_postgres_bench_control", None)
    |> map_error(ControlSettingsRefused),
  )
  start_connection(config) |> map_error(ControlNotConnected)
}

fn reset_baseline(control: Connection) -> Result(Nil, ReplayError) {
  run_script(control, statement(baseline_reset_sql), 60_000)
  |> replace(Nil)
  |> map_error(BaselineResetRefused)
}

/// The measurements in order: for each caller count, each run, the old
/// stack then the new one.
///
/// ## Parameters
///
/// - `plan`: the plan
///
/// ## Returns
///
/// The caller count, the run number from 1, and the stack of each
/// measurement.
pub fn measurement_order(plan: ReplayPlan) -> List(#(Int, Int, Stack)) {
  flat_map(plan.caller_counts, fn(callers) {
    flat_map(run_numbers(plan.runs, []), fn(run) {
      [#(callers, run, OldStack), #(callers, run, NewStack)]
    })
  })
}

fn run_numbers(runs: Int, numbers: List(Int)) -> List(Int) {
  case runs < 1 {
    True -> numbers
    False -> run_numbers(runs - 1, [runs, ..numbers])
  }
}

fn measure(
  stack: Stack,
  callers: Int,
  run: Int,
  sessions: List(PlannedSession),
  plan: ReplayPlan,
  server: ServerSettings,
) -> Result(RunResult, ReplayError) {
  case start_pool(stack, plan.pool_size, server) {
    Error(failure) -> Ok(RunNotStarted(stack, callers, run, failure))
    Ok(running) -> measure_pool(running, stack, callers, run, sessions, plan)
  }
}

fn start_pool(
  stack: Stack,
  size: Int,
  server: ServerSettings,
) -> Result(RunningPool, PoolStartFailure) {
  case stack {
    OldStack ->
      start_old_pool(
        server,
        new_name("dream_postgres_bench_old_pool"),
        size,
        "dream_postgres_bench_old",
      )
      |> map_ok(RunningOld)
      |> map_error(OldPoolNotStarted)
    NewStack ->
      start_new_pool(server, size, "dream_postgres_bench_new")
      |> map_ok(RunningNew)
      |> map_error(NewPoolNotStarted)
  }
}

fn stop_pool(running: RunningPool) -> Nil {
  case running {
    RunningOld(pool:) -> stop_old_pool(pool)
    RunningNew(pool:) -> stop_new_pool(pool, 10_000)
  }
}

fn measure_pool(
  running: RunningPool,
  stack: Stack,
  callers: Int,
  run: Int,
  sessions: List(PlannedSession),
  plan: ReplayPlan,
) -> Result(RunResult, ReplayError) {
  use beam_sampler <- try(
    start_sampler(1000, beam_sample) |> map_error(SamplerFailed),
  )
  let started = monotonic_nanoseconds()
  let measure_start = started + plan.warm_up_seconds * 1_000_000_000
  let window =
    Window(
      measure_start:,
      measure_end: measure_start + plan.measured_seconds * 1_000_000_000,
    )
  let reports = new_subject()
  let session_count = length(sessions)
  run_numbers(callers, [])
  |> each(fn(caller) {
    let offset = { caller - 1 } * session_count / callers
    spawn_unlinked(fn() {
      send(
        reports,
        caller_loop(
          running,
          sessions,
          drop(sessions, offset),
          window,
          plan.deadline_milliseconds,
          new_statistics(),
        ),
      )
    })
  })
  let #(statistics, callers_missing) =
    collect_reports(
      reports,
      callers,
      window.measure_end + 120_000_000_000,
      new_statistics(),
    )
  let samples = stop_sampler(beam_sampler)
  stop_pool(running)
  use samples <- map_ok(samples |> map_error(SamplerFailed))
  RunMeasured(
    stack:,
    callers:,
    run:,
    measured_seconds: plan.measured_seconds,
    statistics:,
    callers_missing:,
    samples:,
  )
}

fn caller_loop(
  running: RunningPool,
  all_sessions: List(PlannedSession),
  remaining: List(PlannedSession),
  window: Window,
  deadline_milliseconds: Int,
  statistics: Statistics,
) -> Statistics {
  case monotonic_nanoseconds() >= window.measure_end {
    True -> statistics
    False ->
      caller_next_session(
        running,
        all_sessions,
        remaining,
        window,
        deadline_milliseconds,
        statistics,
      )
  }
}

fn caller_next_session(
  running: RunningPool,
  all_sessions: List(PlannedSession),
  remaining: List(PlannedSession),
  window: Window,
  deadline_milliseconds: Int,
  statistics: Statistics,
) -> Statistics {
  case remaining {
    [] ->
      caller_loop(
        running,
        all_sessions,
        all_sessions,
        window,
        deadline_milliseconds,
        statistics,
      )
    [session, ..rest] ->
      caller_loop(
        running,
        all_sessions,
        rest,
        window,
        deadline_milliseconds,
        replay_session(
          running,
          session,
          window,
          deadline_milliseconds,
          statistics,
        ),
      )
  }
}

fn replay_session(
  running: RunningPool,
  session: PlannedSession,
  window: Window,
  deadline_milliseconds: Int,
  statistics: Statistics,
) -> Statistics {
  case running {
    RunningOld(pool:) ->
      replay_old_session(
        pool,
        session,
        window,
        deadline_milliseconds,
        statistics,
      )
    RunningNew(pool:) ->
      replay_new_session(
        pool,
        session,
        window,
        deadline_milliseconds,
        statistics,
      )
  }
}

/// Waits for the report of each caller until the deadline. A caller that
/// has not reported by then counts as missing.
fn collect_reports(
  reports: Subject(Statistics),
  waiting: Int,
  deadline: Int,
  collected: Statistics,
) -> #(Statistics, Int) {
  case waiting < 1 {
    True -> #(collected, 0)
    False -> {
      let wait = max(0, { deadline - monotonic_nanoseconds() } / 1_000_000)
      receive(reports, wait)
      |> collected_report(reports, waiting, deadline, collected)
    }
  }
}

fn collected_report(
  report: Result(Statistics, Nil),
  reports: Subject(Statistics),
  waiting: Int,
  deadline: Int,
  collected: Statistics,
) -> #(Statistics, Int) {
  case report {
    Ok(statistics) ->
      collect_reports(
        reports,
        waiting - 1,
        deadline,
        merge_statistics(collected, statistics),
      )
    Error(Nil) -> #(collected, waiting)
  }
}

// Results ---------------------------------------------------------------------

/// The name of a stack in the results.
///
/// ## Parameters
///
/// - `stack`: the stack
///
/// ## Returns
///
/// `old` or `new`.
pub fn stack_name(stack: Stack) -> String {
  case stack {
    OldStack -> "old"
    NewStack -> "new"
  }
}

fn result_to_json(result: RunResult) -> Json {
  case result {
    RunNotStarted(stack:, callers:, run:, failure:) ->
      object([
        #("stack", json.string(stack_name(stack))),
        #("callers", json.int(callers)),
        #("run", json.int(run)),
        #("not_started", json.string(inspect(failure))),
      ])
    RunMeasured(
      stack:,
      callers:,
      run:,
      measured_seconds:,
      statistics:,
      callers_missing:,
      samples:,
    ) ->
      object([
        #("stack", json.string(stack_name(stack))),
        #("callers", json.int(callers)),
        #("run", json.int(run)),
        #("measured_seconds", json.int(measured_seconds)),
        #("steps", json.int(statistics.steps)),
        #(
          "queries_per_second",
          json.float(queries_per_second(statistics, measured_seconds)),
        ),
        #("latency_microseconds", latency_json(statistics)),
        #("matched", json.int(statistics.matched)),
        #("mismatched", json.int(statistics.mismatched)),
        #("step_failures", counts_json(statistics.step_failures)),
        #("session_failures", counts_json(statistics.session_failures)),
        #("callers_missing", json.int(callers_missing)),
        #(
          "latency_buckets",
          json.array(buckets(statistics.latency_microseconds), fn(bucket) {
            json.preprocessed_array([json.int(bucket.0), json.int(bucket.1)])
          }),
        ),
        #("samples", json.array(samples, beam_sample_json)),
      ])
  }
}

fn queries_per_second(statistics: Statistics, measured_seconds: Int) -> Float {
  to_float(statistics.steps) /. to_float(max(measured_seconds, 1))
}

fn latency_json(statistics: Statistics) -> Json {
  object(
    map([#("p50", 0.5), #("p95", 0.95), #("p99", 0.99)], fn(named) {
      #(named.0, percentile_json(statistics, named.1))
    }),
  )
}

fn percentile_json(statistics: Statistics, fraction: Float) -> Json {
  case percentile(statistics.latency_microseconds, fraction) {
    Ok(value) -> json.int(value)
    Error(HistogramEmpty) | Error(FractionOutOfRange(..)) -> json.null()
  }
}

fn counts_json(counts: Dict(String, Int)) -> Json {
  counts
  |> to_list
  |> map(fn(entry) { #(entry.0, json.int(entry.1)) })
  |> object
}

/// The JSON of a BEAM sample.
///
/// ## Parameters
///
/// - `sample`: the sample
///
/// ## Returns
///
/// The object with the seconds, the memory, the processes and the ports.
pub fn beam_sample_json(sample: BeamSample) -> Json {
  object([
    #("seconds", json.int(sample.seconds)),
    #("memory_bytes", json.int(sample.memory_bytes)),
    #("processes", json.int(sample.processes)),
    #("ports", json.int(sample.ports)),
  ])
}

fn summary_line(result: RunResult) -> String {
  case result {
    RunNotStarted(stack:, callers:, run:, failure:) ->
      stack_name(stack)
      <> " callers="
      <> to_string(callers)
      <> " run="
      <> to_string(run)
      <> " not started: "
      <> inspect(failure)
    RunMeasured(stack:, callers:, run:, measured_seconds:, statistics:, ..) ->
      stack_name(stack)
      <> " callers="
      <> to_string(callers)
      <> " run="
      <> to_string(run)
      <> " qps="
      <> float_to_string(queries_per_second(statistics, measured_seconds))
      <> " p50/p95/p99 us="
      <> percentile_text(statistics, 0.5)
      <> "/"
      <> percentile_text(statistics, 0.95)
      <> "/"
      <> percentile_text(statistics, 0.99)
      <> " matched="
      <> to_string(statistics.matched)
      <> "/"
      <> to_string(statistics.steps)
  }
}

fn percentile_text(statistics: Statistics, fraction: Float) -> String {
  case percentile(statistics.latency_microseconds, fraction) {
    Ok(value) -> to_string(value)
    Error(HistogramEmpty) | Error(FractionOutOfRange(..)) -> "none"
  }
}
