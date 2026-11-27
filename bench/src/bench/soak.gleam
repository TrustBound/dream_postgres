//// The soak of the new stack: 60 minutes of load with a seeded fault
//// schedule, then the pass rule on the BEAM and on the server.
////
//// - Load: 500 queries a second from 32 callers, through a pool of 5.
////   Each query carries a unique sequence number and selects it back.
////   Each caller counts exactly one outcome for each query it sends, and
////   checks that each result carries its own number. At its end it counts
////   the messages left in its mailbox: a late second answer would be one.
//// - An audit-shaped writer inserts rows with unique ids, 20 a second.
//// - Faults (bench/fault_schedule): a restart of the bench container
////   every 10 minutes, a network disconnect of 20 seconds every 7
////   minutes, a terminate of one backend every 2 minutes, and a sleep
////   past the deadline on 1 query in 1,000.
//// - Every 10 seconds: the BEAM's memory, processes and ports, and the
////   server's backends.
////
//// The pass rule, for each of the four series: the minute-60 value is
//// within 5% of the minute-10 value, and the least-squares slope over
//// minutes 10 to 60 is under 1% for each 10 minutes. After the load, each
//// insert that worked must be in the table exactly once. For each insert
//// that failed, the soak records whether its row is absent or there once.

import bench/docker.{
  type CommandError, CommandFailed, DockerNotFound, disconnect_network,
  restart_container,
}
import bench/fault_schedule.{
  type Fault, type ScheduledFault, DisconnectNetwork, RestartContainer,
  TerminateBackend, fault_schedule, sleeps_past_deadline,
}
import bench/growth.{
  type GrowthError, type GrowthVerdict, type Sample, NoSampleInWindow, Sample,
  StartValueZero, TooFewMoments, judge_growth,
}
import bench/new_stack.{
  type NewStackStartError, hold_error_label, run_error_label, start_new_pool,
}
import bench/sampler.{
  type SamplerError, beam_sample, start_sampler, stop_sampler,
}
import bench/settings.{
  type ServerSettings, type SettingsError, bench_server, connection_config,
}
import dream_postgres/driver/connection.{
  type ConnectError, type Connection, type Outcome, type RunError,
  type ScriptError, run, run_script, start as start_connection, statement,
  stop as stop_connection,
}
import dream_postgres/driver/pool.{
  type HoldError, type Pool, hold, stop as stop_pool,
}
import dream_postgres/internal/cell.{type Cell, Text}
import gleam/bit_array.{from_string, to_string as bit_array_to_string}
import gleam/dict.{
  type Dict, fold as fold_dictionary, get, has_key, insert,
  new as empty_dictionary, to_list,
}
import gleam/erlang/process.{
  type Subject, new_subject, receive, send, sleep, spawn_unlinked,
}
import gleam/int.{max, parse, to_float, to_string}
import gleam/io.{println}
import gleam/json.{type Json, object}
import gleam/list.{
  all, append, each, filter_map, fold, length, map, reverse, take, try_fold,
}
import gleam/option.{None}
import gleam/result.{map as map_ok, map_error, replace, try, unwrap}
import gleam/string.{inspect, join}
import simplifile.{type FileError, write}

/// The settings of a soak.
pub type SoakPlan {
  SoakPlan(
    seed: Int,
    duration_seconds: Int,
    sample_interval_seconds: Int,
    callers: Int,
    queries_per_second: Int,
    audit_inserts_per_second: Int,
    pool_size: Int,
    /// The deadline of each hold and each query.
    deadline_milliseconds: Int,
    /// The sleep of a query that sleeps past its deadline.
    slow_sleep_seconds: Int,
    /// The start and the end of the window of the pass rule.
    rule_start_seconds: Int,
    rule_end_seconds: Int,
  )
}

/// One sample of the soak.
pub type SoakSample {
  SoakSample(
    seconds: Int,
    memory_bytes: Int,
    processes: Int,
    ports: Int,
    /// The client backends of the bench database, or the label of the
    /// failed query while the server is away.
    backends: Result(Int, String),
  )
}

/// What one load caller counted.
pub type CallerReport {
  CallerReport(
    sent: Int,
    /// The results that carried their own sequence number.
    own_number: Int,
    /// The results that carried another number, or another shape.
    wrong_number: Int,
    /// Up to 20 wrong results: the sequence number and what came back.
    wrong_examples: List(#(Int, String)),
    failures: Dict(String, Int),
    /// The messages left in the caller's mailbox at its end.
    stray_messages: Int,
  )
}

/// What the audit writer did.
pub type AuditReport {
  AuditReport(
    /// The ids 1 to `sent` were sent.
    sent: Int,
    /// The ids whose insert failed, with the label of the failure.
    failed: Dict(Int, String),
  )
}

/// The check of the audit table after the load.
pub type AuditVerification {
  AuditVerification(
    worked_present_once: Int,
    worked_absent: Int,
    worked_duplicated: Int,
    failed_absent: Int,
    failed_present_once: Int,
    failed_duplicated: Int,
    /// Rows whose id was never sent.
    unknown_ids: Int,
  )
}

/// One fault as it ran.
pub type FaultRecord {
  FaultRecord(
    scheduled: ScheduledFault,
    /// The second it started, from the start of the soak.
    started_seconds: Int,
    outcome: Result(Nil, String),
  )
}

/// The verdicts of the four series.
pub type SoakVerdicts {
  SoakVerdicts(
    memory: Result(GrowthVerdict, GrowthError),
    processes: Result(GrowthVerdict, GrowthError),
    ports: Result(GrowthVerdict, GrowthError),
    backends: Result(GrowthVerdict, GrowthError),
  )
}

/// Everything the soak found.
pub type SoakResult {
  SoakResult(
    plan: SoakPlan,
    load: CallerReport,
    callers_missing: Int,
    audit: Result(AuditReport, Nil),
    verification: Result(AuditVerification, String),
    faults: Result(List(FaultRecord), Nil),
    samples: List(SoakSample),
    verdicts: SoakVerdicts,
    passed: Bool,
  )
}

/// Why the soak stopped before its end.
pub type SoakError {
  SoakSettingsRefused(error: SettingsError)
  SoakControlNotConnected(error: ConnectError)
  AuditTableRefused(error: ScriptError)
  SoakPoolNotStarted(error: NewStackStartError)
  SoakSamplerFailed(error: SamplerError)
  SoakResultsUnwritable(path: String, error: FileError)
}

type AuditFailure {
  AuditHoldFailed(error: HoldError)
  AuditRunFailed(error: RunError)
}

const application_name = "dream_postgres_bench_soak"

const audit_table_sql =
  "CREATE TABLE IF NOT EXISTS bench_audit (
  id bigint NOT NULL,
  event_type text NOT NULL,
  occurred_at timestamptz NOT NULL DEFAULT now(),
  payload jsonb NOT NULL
);
TRUNCATE bench_audit"

const audit_insert_sql =
  "INSERT INTO bench_audit (id, event_type, payload)
VALUES ($1::int8, 'bench.soak', jsonb_build_object('id', $1::int8))"

const audit_count_sql = "SELECT id, count(*) FROM bench_audit GROUP BY id"

const backends_sql =
  "SELECT count(*) FROM pg_stat_activity
WHERE datname = current_database() AND backend_type = 'client backend'"

const terminate_sql =
  "WITH soak AS (
  SELECT pid,
         row_number() OVER (ORDER BY pid) AS position,
         count(*) OVER () AS total
  FROM pg_stat_activity
  WHERE application_name = 'dream_postgres_bench_soak'
    AND pid <> pg_backend_pid()
)
SELECT pg_terminate_backend(pid) FROM soak
WHERE position = 1 + ($1::int8 % total)"

const query_sql = "SELECT $1::int8"

const slow_query_sql = "SELECT $1::int8 FROM pg_sleep($2::float8)"

@external(erlang, "bench_ffi", "monotonic_nanoseconds")
fn monotonic_nanoseconds() -> Int

@external(erlang, "bench_ffi", "message_queue_length")
fn message_queue_length() -> Int

/// The plan of the soak: 60 minutes, samples every 10 seconds, 500
/// queries a second from 32 callers, 20 audit inserts a second, a pool
/// of 5, a deadline of 2 seconds, sleeps of 3 seconds, and the pass rule
/// over minutes 10 to 60.
///
/// ## Parameters
///
/// - `seed`: the seed of the fault schedule
///
/// ## Returns
///
/// The plan.
pub fn soak_plan(seed: Int) -> SoakPlan {
  SoakPlan(
    seed:,
    duration_seconds: 3600,
    sample_interval_seconds: 10,
    callers: 32,
    queries_per_second: 500,
    audit_inserts_per_second: 20,
    pool_size: 5,
    deadline_milliseconds: 2000,
    slow_sleep_seconds: 3,
    rule_start_seconds: 600,
    rule_end_seconds: 3600,
  )
}

/// Runs the soak and writes its result as JSON.
///
/// ## Parameters
///
/// - `plan`: the plan
/// - `results_path`: the results file
///
/// ## Returns
///
/// - `Ok(SoakResult)`: what the soak found, with `passed`
/// - `Error(SoakError)`: the soak could not start, or its result could
///   not be written
pub fn run_soak(
  plan: SoakPlan,
  results_path: String,
) -> Result(SoakResult, SoakError) {
  let server = bench_server()
  use control <- try(start_control(server))
  let outcome = {
    use _created <- try(
      run_script(control, statement(audit_table_sql), 30_000)
      |> map_error(AuditTableRefused),
    )
    use pool <- try(
      start_new_pool(server, plan.pool_size, application_name)
      |> map_error(SoakPoolNotStarted),
    )
    let result = soak_with_pool(plan, control, pool)
    stop_pool(pool, 10_000)
    use result <- try(result)
    println(summary_line(result))
    write(to: results_path, contents: json.to_string(result_to_json(result)))
    |> map_error(SoakResultsUnwritable(results_path, _))
    |> replace(result)
  }
  stop_connection(control)
  outcome
}

fn start_control(server: ServerSettings) -> Result(Connection, SoakError) {
  use config <- try(
    connection_config(server, "dream_postgres_bench_soak_control", None)
    |> map_error(SoakSettingsRefused),
  )
  start_connection(config) |> map_error(SoakControlNotConnected)
}

fn soak_with_pool(
  plan: SoakPlan,
  control: Connection,
  pool: Pool(Nil),
) -> Result(SoakResult, SoakError) {
  use soak_sampler <- try(
    start_sampler(plan.sample_interval_seconds * 1000, fn(seconds) {
      soak_sample(control, seconds)
    })
    |> map_error(SoakSamplerFailed),
  )
  let started = monotonic_nanoseconds()
  let stop_at = started + plan.duration_seconds * 1_000_000_000
  let caller_reports = new_subject()
  let audit_reports = new_subject()
  let fault_reports = new_subject()
  start_callers(plan, pool, started, stop_at, caller_reports)
  spawn_unlinked(fn() {
    send(
      audit_reports,
      audit_loop(plan, pool, started, stop_at, 1, empty_dictionary()),
    )
  })
  spawn_unlinked(fn() {
    send(
      fault_reports,
      fault_loop(
        fault_schedule(plan.seed, plan.duration_seconds),
        control,
        started,
        [],
      ),
    )
  })
  let report_deadline = stop_at + 120_000_000_000
  let #(load, callers_missing) =
    collect_callers(
      caller_reports,
      plan.callers,
      report_deadline,
      empty_report(),
    )
  let audit = receive(audit_reports, wait_until(report_deadline))
  let faults = receive(fault_reports, wait_until(report_deadline))
  let samples = stop_sampler(soak_sampler)
  use samples <- try(samples |> map_error(SoakSamplerFailed))
  let verification = verify_audit(control, audit)
  let verdicts = judge_samples(plan, samples)
  Ok(SoakResult(
    plan:,
    load:,
    callers_missing:,
    audit:,
    verification:,
    faults:,
    samples:,
    verdicts:,
    passed: soak_passed(load, callers_missing, verification, verdicts),
  ))
}

fn wait_until(deadline: Int) -> Int {
  max(0, { deadline - monotonic_nanoseconds() } / 1_000_000)
}

// Samples ---------------------------------------------------------------------

fn soak_sample(control: Connection, seconds: Int) -> SoakSample {
  let beam = beam_sample(seconds)
  SoakSample(
    seconds:,
    memory_bytes: beam.memory_bytes,
    processes: beam.processes,
    ports: beam.ports,
    backends: count_backends(control),
  )
}

fn count_backends(control: Connection) -> Result(Int, String) {
  run(control, statement(backends_sql), [], [], 2000)
  |> map_error(run_error_label)
  |> try(single_integer)
}

/// The integer of a result of one row with one text field.
fn single_integer(outcome: Outcome) -> Result(Int, String) {
  case outcome.result.rows {
    [[Text(bytes)]] -> integer_of_bytes(bytes)
    rows -> Error("unexpected rows " <> inspect(rows))
  }
}

fn integer_of_bytes(bytes: BitArray) -> Result(Int, String) {
  bit_array_to_string(bytes)
  |> try(parse)
  |> map_error(fn(_nothing) { "not an integer: " <> inspect(bytes) })
}

// Load ------------------------------------------------------------------------

fn start_callers(
  plan: SoakPlan,
  pool: Pool(Nil),
  started: Int,
  stop_at: Int,
  reports: Subject(CallerReport),
) -> Nil {
  let interval = plan.callers * 1_000_000_000 / max(plan.queries_per_second, 1)
  caller_indexes(plan.callers, [])
  |> each(fn(caller) {
    let first_due = started + caller * interval / max(plan.callers, 1)
    spawn_unlinked(fn() {
      let report =
        load_loop(
          plan,
          pool,
          caller,
          0,
          first_due,
          interval,
          stop_at,
          empty_report(),
        )
      send(
        reports,
        CallerReport(..report, stray_messages: message_queue_length()),
      )
    })
  })
}

fn caller_indexes(count: Int, indexes: List(Int)) -> List(Int) {
  case count < 1 {
    True -> indexes
    False -> caller_indexes(count - 1, [count - 1, ..indexes])
  }
}

fn empty_report() -> CallerReport {
  CallerReport(
    sent: 0,
    own_number: 0,
    wrong_number: 0,
    wrong_examples: [],
    failures: empty_dictionary(),
    stray_messages: 0,
  )
}

fn load_loop(
  plan: SoakPlan,
  pool: Pool(Nil),
  caller: Int,
  round: Int,
  due: Int,
  interval: Int,
  stop_at: Int,
  report: CallerReport,
) -> CallerReport {
  let now = monotonic_nanoseconds()
  case now >= stop_at {
    True -> report
    False -> {
      sleep(max(0, { due - now } / 1_000_000))
      let sequence = caller + round * plan.callers
      let report = send_query(plan, pool, sequence, report)
      // A caller that fell behind by more than one interval starts its
      // schedule again from now, so it never sends a burst.
      let next_due = max(due + interval, monotonic_nanoseconds() - interval)
      load_loop(
        plan,
        pool,
        caller,
        round + 1,
        next_due,
        interval,
        stop_at,
        report,
      )
    }
  }
}

fn send_query(
  plan: SoakPlan,
  pool: Pool(Nil),
  sequence: Int,
  report: CallerReport,
) -> CallerReport {
  let #(sql, parameters) = case sleeps_past_deadline(plan.seed, sequence) {
    True -> #(slow_query_sql, [
      text_cell(to_string(sequence)),
      text_cell(to_string(plan.slow_sleep_seconds)),
    ])
    False -> #(query_sql, [text_cell(to_string(sequence))])
  }
  let held =
    hold(pool, plan.deadline_milliseconds, fn(connection) {
      run(
        connection,
        statement(sql),
        parameters,
        [],
        plan.deadline_milliseconds,
      )
    })
  count_outcome(CallerReport(..report, sent: report.sent + 1), sequence, held)
}

fn text_cell(text: String) -> Cell {
  Text(from_string(text))
}

/// Counts exactly one outcome for the query with this sequence number.
fn count_outcome(
  report: CallerReport,
  sequence: Int,
  held: Result(Result(Outcome, RunError), HoldError),
) -> CallerReport {
  case held {
    Ok(Ok(outcome)) -> count_rows(report, sequence, outcome.result.rows)
    Ok(Error(error)) -> count_failure(report, run_error_label(error))
    Error(error) -> count_failure(report, hold_error_label(error))
  }
}

fn count_rows(
  report: CallerReport,
  sequence: Int,
  rows: List(List(Cell)),
) -> CallerReport {
  case rows == [[text_cell(to_string(sequence))]] {
    True -> CallerReport(..report, own_number: report.own_number + 1)
    False ->
      CallerReport(
        ..report,
        wrong_number: report.wrong_number + 1,
        wrong_examples: take(
          [#(sequence, inspect(rows)), ..report.wrong_examples],
          20,
        ),
      )
  }
}

fn count_failure(report: CallerReport, label: String) -> CallerReport {
  CallerReport(..report, failures: add_count(report.failures, label, 1))
}

fn add_count(
  counts: Dict(String, Int),
  label: String,
  count: Int,
) -> Dict(String, Int) {
  insert(counts, label, { get(counts, label) |> unwrap(0) } + count)
}

fn collect_callers(
  reports: Subject(CallerReport),
  waiting: Int,
  deadline: Int,
  collected: CallerReport,
) -> #(CallerReport, Int) {
  case waiting < 1 {
    True -> #(collected, 0)
    False ->
      receive(reports, wait_until(deadline))
      |> collected_caller(reports, waiting, deadline, collected)
  }
}

fn collected_caller(
  report: Result(CallerReport, Nil),
  reports: Subject(CallerReport),
  waiting: Int,
  deadline: Int,
  collected: CallerReport,
) -> #(CallerReport, Int) {
  case report {
    Ok(report) ->
      collect_callers(
        reports,
        waiting - 1,
        deadline,
        merge_reports(collected, report),
      )
    Error(Nil) -> #(collected, waiting)
  }
}

fn merge_reports(first: CallerReport, second: CallerReport) -> CallerReport {
  CallerReport(
    sent: first.sent + second.sent,
    own_number: first.own_number + second.own_number,
    wrong_number: first.wrong_number + second.wrong_number,
    wrong_examples: take(
      append(first.wrong_examples, second.wrong_examples),
      20,
    ),
    failures: fold_dictionary(second.failures, first.failures, add_count),
    stray_messages: first.stray_messages + second.stray_messages,
  )
}

// Audit writer ----------------------------------------------------------------

fn audit_loop(
  plan: SoakPlan,
  pool: Pool(Nil),
  started: Int,
  stop_at: Int,
  next_id: Int,
  failed: Dict(Int, String),
) -> AuditReport {
  let now = monotonic_nanoseconds()
  case now >= stop_at {
    True -> AuditReport(sent: next_id - 1, failed:)
    False -> {
      let interval = 1_000_000_000 / max(plan.audit_inserts_per_second, 1)
      let due = started + { next_id - 1 } * interval
      sleep(max(0, { due - now } / 1_000_000))
      let failed =
        record_audit_failure(
          failed,
          next_id,
          insert_audit_row(plan, pool, next_id),
        )
      audit_loop(plan, pool, started, stop_at, next_id + 1, failed)
    }
  }
}

fn record_audit_failure(
  failed: Dict(Int, String),
  id: Int,
  inserted: Result(Nil, AuditFailure),
) -> Dict(Int, String) {
  case inserted {
    Ok(Nil) -> failed
    Error(failure) -> insert(failed, id, audit_failure_label(failure))
  }
}

fn insert_audit_row(
  plan: SoakPlan,
  pool: Pool(Nil),
  id: Int,
) -> Result(Nil, AuditFailure) {
  hold(pool, plan.deadline_milliseconds, fn(connection) {
    run(
      connection,
      statement(audit_insert_sql),
      [text_cell(to_string(id))],
      [],
      plan.deadline_milliseconds,
    )
  })
  |> map_error(AuditHoldFailed)
  |> try(fn(inserted) { inserted |> replace(Nil) |> map_error(AuditRunFailed) })
}

fn audit_failure_label(failure: AuditFailure) -> String {
  case failure {
    AuditHoldFailed(error:) -> hold_error_label(error)
    AuditRunFailed(error:) -> run_error_label(error)
  }
}

/// Checks each sent id against the table: an insert that worked must be
/// there exactly once, and an insert that failed is there once or not at
/// all.
fn verify_audit(
  control: Connection,
  audit: Result(AuditReport, Nil),
) -> Result(AuditVerification, String) {
  use report <- try(
    audit |> map_error(fn(_nothing) { "the audit writer did not report" }),
  )
  use outcome <- try(
    run(control, statement(audit_count_sql), [], [], 60_000)
    |> map_error(run_error_label),
  )
  use counts <- try(row_counts(outcome.result.rows))
  Ok(audit_verification(report, counts))
}

fn row_counts(rows: List(List(Cell))) -> Result(Dict(Int, Int), String) {
  try_fold(rows, empty_dictionary(), fn(counts, row) {
    case row {
      [Text(id), Text(count)] -> {
        use id <- try(integer_of_bytes(id))
        use count <- try(integer_of_bytes(count))
        Ok(insert(counts, id, count))
      }
      _other -> Error("unexpected row " <> inspect(row))
    }
  })
}

/// The verification of the audit rows, from what the writer sent and the
/// count of each id in the table.
///
/// ## Parameters
///
/// - `report`: what the writer sent and which inserts failed
/// - `counts`: the number of rows of each id in the table
///
/// ## Returns
///
/// The counts of each case.
pub fn audit_verification(
  report: AuditReport,
  counts: Dict(Int, Int),
) -> AuditVerification {
  let empty =
    AuditVerification(
      worked_present_once: 0,
      worked_absent: 0,
      worked_duplicated: 0,
      failed_absent: 0,
      failed_present_once: 0,
      failed_duplicated: 0,
      unknown_ids: 0,
    )
  let checked =
    fold(sent_ids(report.sent, []), empty, fn(verification, id) {
      count_audit_id(
        verification,
        get(counts, id) |> unwrap(0),
        has_key(report.failed, id),
      )
    })
  AuditVerification(
    ..checked,
    unknown_ids: counts
      |> to_list
      |> filter_map(fn(entry) {
        case entry.0 >= 1 && entry.0 <= report.sent {
          True -> Error(Nil)
          False -> Ok(entry.0)
        }
      })
      |> length,
  )
}

fn sent_ids(sent: Int, ids: List(Int)) -> List(Int) {
  case sent < 1 {
    True -> ids
    False -> sent_ids(sent - 1, [sent, ..ids])
  }
}

fn count_audit_id(
  verification: AuditVerification,
  rows: Int,
  failed: Bool,
) -> AuditVerification {
  case failed, rows {
    False, 1 ->
      AuditVerification(
        ..verification,
        worked_present_once: verification.worked_present_once + 1,
      )
    False, 0 ->
      AuditVerification(
        ..verification,
        worked_absent: verification.worked_absent + 1,
      )
    False, _more ->
      AuditVerification(
        ..verification,
        worked_duplicated: verification.worked_duplicated + 1,
      )
    True, 0 ->
      AuditVerification(
        ..verification,
        failed_absent: verification.failed_absent + 1,
      )
    True, 1 ->
      AuditVerification(
        ..verification,
        failed_present_once: verification.failed_present_once + 1,
      )
    True, _more ->
      AuditVerification(
        ..verification,
        failed_duplicated: verification.failed_duplicated + 1,
      )
  }
}

// Faults ----------------------------------------------------------------------

fn fault_loop(
  schedule: List(ScheduledFault),
  control: Connection,
  started: Int,
  records: List(FaultRecord),
) -> List(FaultRecord) {
  case schedule {
    [] -> reverse(records)
    [scheduled, ..rest] -> {
      let due = started + scheduled.at_seconds * 1_000_000_000
      sleep(max(0, { due - monotonic_nanoseconds() } / 1_000_000))
      let started_seconds =
        { monotonic_nanoseconds() - started } / 1_000_000_000
      let record =
        FaultRecord(
          scheduled:,
          started_seconds:,
          outcome: run_fault(scheduled.fault, control),
        )
      fault_loop(rest, control, started, [record, ..records])
    }
  }
}

fn run_fault(fault: Fault, control: Connection) -> Result(Nil, String) {
  case fault {
    RestartContainer -> restart_container() |> map_error(command_error_text)
    DisconnectNetwork(reconnect_after_seconds:) ->
      disconnect_network(reconnect_after_seconds)
      |> map_error(command_error_text)
    TerminateBackend(choice:) ->
      run(
        control,
        statement(terminate_sql),
        [text_cell(to_string(choice))],
        [],
        5000,
      )
      |> replace(Nil)
      |> map_error(run_error_label)
  }
}

fn command_error_text(error: CommandError) -> String {
  case error {
    DockerNotFound -> "docker is not on the PATH"
    CommandFailed(arguments:, status:, output:) ->
      "docker "
      <> join(arguments, " ")
      <> " exited with "
      <> to_string(status)
      <> ": "
      <> inspect(output)
  }
}

// Verdicts --------------------------------------------------------------------

fn judge_samples(plan: SoakPlan, samples: List(SoakSample)) -> SoakVerdicts {
  let judge = fn(series: List(Sample)) {
    judge_growth(series, plan.rule_start_seconds, plan.rule_end_seconds)
  }
  SoakVerdicts(
    memory: judge(
      map(samples, fn(sample) {
        Sample(sample.seconds, to_float(sample.memory_bytes))
      }),
    ),
    processes: judge(
      map(samples, fn(sample) {
        Sample(sample.seconds, to_float(sample.processes))
      }),
    ),
    ports: judge(
      map(samples, fn(sample) { Sample(sample.seconds, to_float(sample.ports)) }),
    ),
    backends: judge(
      filter_map(samples, fn(sample) {
        sample.backends
        |> map_ok(fn(backends) { Sample(sample.seconds, to_float(backends)) })
        |> map_error(fn(_label) { Nil })
      }),
    ),
  )
}

fn verdict_passed(verdict: Result(GrowthVerdict, GrowthError)) -> Bool {
  case verdict {
    Ok(verdict) -> verdict.passed
    Error(NoSampleInWindow) | Error(TooFewMoments) | Error(StartValueZero) ->
      False
  }
}

fn soak_passed(
  load: CallerReport,
  callers_missing: Int,
  verification: Result(AuditVerification, String),
  verdicts: SoakVerdicts,
) -> Bool {
  let audit_passed = case verification {
    Ok(checked) ->
      checked.worked_absent == 0
      && checked.worked_duplicated == 0
      && checked.failed_duplicated == 0
      && checked.unknown_ids == 0
    Error(_reason) -> False
  }
  let counts_passed =
    callers_missing == 0
    && load.wrong_number == 0
    && load.stray_messages == 0
    && load.sent == load.own_number + count_failures(load.failures)
  audit_passed
  && counts_passed
  && all(
    [verdicts.memory, verdicts.processes, verdicts.ports, verdicts.backends],
    verdict_passed,
  )
}

fn count_failures(failures: Dict(String, Int)) -> Int {
  fold_dictionary(failures, 0, fn(total, _label, count) { total + count })
}

// Results ---------------------------------------------------------------------

fn result_to_json(result: SoakResult) -> Json {
  object([
    #("seed", json.int(result.plan.seed)),
    #("duration_seconds", json.int(result.plan.duration_seconds)),
    #("passed", json.bool(result.passed)),
    #("load", caller_report_json(result.load)),
    #("callers_missing", json.int(result.callers_missing)),
    #("audit", audit_json(result.audit, result.verification)),
    #("faults", faults_json(result.faults)),
    #("verdicts", verdicts_json(result.verdicts)),
    #("samples", json.array(result.samples, sample_json)),
  ])
}

fn caller_report_json(report: CallerReport) -> Json {
  object([
    #("sent", json.int(report.sent)),
    #("own_number", json.int(report.own_number)),
    #("wrong_number", json.int(report.wrong_number)),
    #(
      "wrong_examples",
      json.array(report.wrong_examples, fn(example) {
        object([
          #("sequence", json.int(example.0)),
          #("rows", json.string(example.1)),
        ])
      }),
    ),
    #(
      "failures",
      object(
        map(to_list(report.failures), fn(entry) {
          #(entry.0, json.int(entry.1))
        }),
      ),
    ),
    #("stray_messages", json.int(report.stray_messages)),
  ])
}

fn audit_json(
  audit: Result(AuditReport, Nil),
  verification: Result(AuditVerification, String),
) -> Json {
  let sent = case audit {
    Ok(report) -> json.int(report.sent)
    Error(Nil) -> json.null()
  }
  let failed = case audit {
    Ok(report) ->
      json.array(to_list(report.failed), fn(entry) {
        object([#("id", json.int(entry.0)), #("failure", json.string(entry.1))])
      })
    Error(Nil) -> json.null()
  }
  object([
    #("sent", sent),
    #("failed", failed),
    #("verification", verification_json(verification)),
  ])
}

fn verification_json(verification: Result(AuditVerification, String)) -> Json {
  case verification {
    Error(reason) -> object([#("failed", json.string(reason))])
    Ok(checked) ->
      object([
        #("worked_present_once", json.int(checked.worked_present_once)),
        #("worked_absent", json.int(checked.worked_absent)),
        #("worked_duplicated", json.int(checked.worked_duplicated)),
        #("failed_absent", json.int(checked.failed_absent)),
        #("failed_present_once", json.int(checked.failed_present_once)),
        #("failed_duplicated", json.int(checked.failed_duplicated)),
        #("unknown_ids", json.int(checked.unknown_ids)),
      ])
  }
}

fn faults_json(faults: Result(List(FaultRecord), Nil)) -> Json {
  case faults {
    Error(Nil) -> json.string("the fault injector did not report")
    Ok(records) ->
      json.array(records, fn(record) {
        object([
          #("scheduled_seconds", json.int(record.scheduled.at_seconds)),
          #("started_seconds", json.int(record.started_seconds)),
          #("fault", json.string(inspect(record.scheduled.fault))),
          #("outcome", fault_outcome_json(record.outcome)),
        ])
      })
  }
}

fn fault_outcome_json(outcome: Result(Nil, String)) -> Json {
  case outcome {
    Ok(Nil) -> json.string("ok")
    Error(reason) -> json.string(reason)
  }
}

fn verdicts_json(verdicts: SoakVerdicts) -> Json {
  object([
    #("memory", verdict_json(verdicts.memory)),
    #("processes", verdict_json(verdicts.processes)),
    #("ports", verdict_json(verdicts.ports)),
    #("backends", verdict_json(verdicts.backends)),
  ])
}

fn verdict_json(verdict: Result(GrowthVerdict, GrowthError)) -> Json {
  case verdict {
    Error(error) -> object([#("error", json.string(inspect(error)))])
    Ok(verdict) ->
      object([
        #("start_value", json.float(verdict.start_value)),
        #("end_value", json.float(verdict.end_value)),
        #("change_percent", json.float(verdict.change_percent)),
        #(
          "slope_percent_per_ten_minutes",
          json.float(verdict.slope_percent_per_ten_minutes),
        ),
        #("passed", json.bool(verdict.passed)),
      ])
  }
}

fn sample_json(sample: SoakSample) -> Json {
  object([
    #("seconds", json.int(sample.seconds)),
    #("memory_bytes", json.int(sample.memory_bytes)),
    #("processes", json.int(sample.processes)),
    #("ports", json.int(sample.ports)),
    #("backends", case sample.backends {
      Ok(backends) -> json.int(backends)
      Error(reason) -> json.string(reason)
    }),
  ])
}

fn summary_line(result: SoakResult) -> String {
  "soak passed="
  <> inspect(result.passed)
  <> " sent="
  <> to_string(result.load.sent)
  <> " own_number="
  <> to_string(result.load.own_number)
  <> " wrong_number="
  <> to_string(result.load.wrong_number)
  <> " stray_messages="
  <> to_string(result.load.stray_messages)
}
