//// The replay of one session, the same for both stacks.
////
//// A session runs on one connection, inside a transaction that is rolled
//// back at its end, so each session starts from the same empty tables and
//// the fixed values of the workload never collide with an earlier pass.
//// A step that the recording saw fail runs inside a savepoint, so its
//// failure does not end the transaction. After any other failure the
//// transaction is rolled back and a new one begins, and the session goes
//// on.
////
//// A parameter whose source is `Reused` takes the field of the row that
//// its step returned in this replay, and the stored value when this
//// replay has no such field.

import bench/statistics.{type Statistics, record_session_failure, record_step}
import bench/workload.{
  type Expectation, type Parameter, type Session, type Workload, ExpectFailure,
  ExpectRows, Generated, Recorded, ResetStep, Reused, RunStep, SkippedStep,
}
import gleam/dict.{type Dict, get, insert, new as empty_dictionary}
import gleam/list.{
  drop, filter, filter_map, first, flat_map, fold, index_map, map,
}
import gleam/result.{try}
import gleam/set.{type Set, contains, from_list}

const savepoint = "SAVEPOINT bench_step"

const rollback_to_savepoint = "ROLLBACK TO SAVEPOINT bench_step"

const release_savepoint = "RELEASE SAVEPOINT bench_step"

/// One step that both stacks run.
pub type PlannedStep {
  PlannedStep(
    /// The index of the step in its session, as `Reused` names it.
    index: Int,
    sql: String,
    parameters: List(Parameter),
    expectation: Expectation,
    /// Whether a later step of the session reuses a field of its rows.
    keep_rows: Bool,
  )
}

/// The steps of one session that both stacks run.
pub type PlannedSession {
  PlannedSession(fixture: String, steps: List(PlannedStep))
}

/// The result of one step on a stack: the raw rows of the stack, or its
/// failure.
pub type StepResult(raw_rows, failure) {
  StepReturned(count: Int, rows: raw_rows)
  StepFailed(failure: failure)
}

/// The measured window, in monotonic nanoseconds.
pub type Window {
  Window(measure_start: Int, measure_end: Int)
}

/// What a stack does for the replay on one held connection.
pub type StackSession(raw_rows, field, failure) {
  StackSession(
    /// Runs a step with the kept fields of the earlier steps, by step
    /// index.
    run_step: fn(PlannedStep, Dict(Int, List(List(field)))) ->
      StepResult(raw_rows, failure),
    /// Runs a transaction command, such as `SAVEPOINT`, and gives the
    /// label of its failure.
    run_command: fn(String) -> Result(Nil, String),
    /// The fields of the raw rows, for the later steps that reuse them.
    row_fields: fn(raw_rows) -> List(List(field)),
    failure_label: fn(failure) -> String,
    /// The clock, in monotonic nanoseconds.
    now: fn() -> Int,
  )
}

/// The sessions that both stacks run: the run steps of each session, with
/// the resets and the skipped steps left out. A session with no run step
/// is left out.
///
/// ## Parameters
///
/// - `workload`: the workload
///
/// ## Returns
///
/// The planned sessions, in order.
pub fn plan_workload(workload: Workload) -> List(PlannedSession) {
  workload.sessions
  |> map(plan_session)
  |> filter(fn(session) { session.steps != [] })
}

/// The run steps of one session.
///
/// ## Parameters
///
/// - `session`: the session
///
/// ## Returns
///
/// The planned session.
pub fn plan_session(session: Session) -> PlannedSession {
  let reused_steps = reused_step_indexes(session)
  let steps =
    session.steps
    |> index_map(fn(step, index) { #(index, step) })
    |> filter_map(fn(numbered_step) {
      let #(index, step) = numbered_step
      case step {
        RunStep(sql:, parameters:, expectation:) ->
          Ok(PlannedStep(
            index:,
            sql:,
            parameters:,
            expectation:,
            keep_rows: contains(reused_steps, index),
          ))
        ResetStep(..) | SkippedStep(..) -> Error(Nil)
      }
    })
  PlannedSession(session.fixture, steps)
}

fn reused_step_indexes(session: Session) -> Set(Int) {
  session.steps
  |> flat_map(fn(step) {
    case step {
      RunStep(parameters:, ..) -> filter_map(parameters, reused_step_index)
      ResetStep(..) | SkippedStep(..) -> []
    }
  })
  |> from_list
}

fn reused_step_index(parameter: Parameter) -> Result(Int, Nil) {
  case parameter.source {
    Reused(step:, ..) -> Ok(step)
    Generated | Recorded -> Error(Nil)
  }
}

/// The field that a reused parameter names, from the kept rows of this
/// replay.
///
/// ## Parameters
///
/// - `kept`: the fields of the kept steps, by step index
/// - `step`: the step index
/// - `row`: the row, from 0
/// - `column`: the column, from 0
///
/// ## Returns
///
/// - `Ok(field)`: the field
/// - `Error(Nil)`: this replay has no such step, row or column
pub fn kept_field(
  kept: Dict(Int, List(List(field))),
  step: Int,
  row: Int,
  column: Int,
) -> Result(field, Nil) {
  use rows <- try(get(kept, step))
  use fields <- try(rows |> drop(row) |> first)
  fields |> drop(column) |> first
}

/// Whether a result matches the recording.
///
/// ## Parameters
///
/// - `expectation`: what the recording saw
/// - `result`: what the stack gave
///
/// ## Returns
///
/// `True` for the same row count, or for a failure where the recording
/// failed.
pub fn matches(
  expectation: Expectation,
  result: StepResult(raw_rows, failure),
) -> Bool {
  case expectation, result {
    ExpectRows(count: expected), StepReturned(count:, ..) -> expected == count
    ExpectFailure, StepFailed(..) -> True
    ExpectRows(..), StepFailed(..) | ExpectFailure, StepReturned(..) -> False
  }
}

/// Replays the steps of a session on a connection that is already in a
/// transaction.
///
/// ## Parameters
///
/// - `steps`: the planned steps
/// - `stack`: what the stack does on its connection
/// - `window`: the measured window. A step counts when it starts and ends
///   inside it.
/// - `statistics`: the counts so far
///
/// ## Returns
///
/// The counts with the steps of this session.
pub fn replay_steps(
  steps: List(PlannedStep),
  stack: StackSession(raw_rows, field, failure),
  window: Window,
  statistics: Statistics,
) -> Statistics {
  let #(statistics, _kept) =
    fold(steps, #(statistics, empty_dictionary()), fn(state, step) {
      let #(statistics, kept) = state
      replay_step(step, stack, window, statistics, kept)
    })
  statistics
}

fn replay_step(
  step: PlannedStep,
  stack: StackSession(raw_rows, field, failure),
  window: Window,
  statistics: Statistics,
  kept: Dict(Int, List(List(field))),
) -> #(Statistics, Dict(Int, List(List(field)))) {
  let statistics = before_step(step, stack, statistics)
  let started = stack.now()
  let result = stack.run_step(step, kept)
  let ended = stack.now()
  let statistics = case
    started >= window.measure_start && ended <= window.measure_end
  {
    True ->
      record_step(
        statistics,
        { ended - started } / 1000,
        matches(step.expectation, result),
        failure_label(stack, result),
      )
    False -> statistics
  }
  let statistics = after_step(step, stack, result, statistics)
  #(statistics, keep_rows(step, stack, result, kept))
}

fn failure_label(
  stack: StackSession(raw_rows, field, failure),
  result: StepResult(raw_rows, failure),
) -> Result(String, Nil) {
  case result {
    StepReturned(..) -> Error(Nil)
    StepFailed(failure:) -> Ok(stack.failure_label(failure))
  }
}

fn before_step(
  step: PlannedStep,
  stack: StackSession(raw_rows, field, failure),
  statistics: Statistics,
) -> Statistics {
  case step.expectation {
    ExpectFailure -> run_commands(stack, [savepoint], statistics)
    ExpectRows(..) -> statistics
  }
}

fn after_step(
  step: PlannedStep,
  stack: StackSession(raw_rows, field, failure),
  result: StepResult(raw_rows, failure),
  statistics: Statistics,
) -> Statistics {
  case step.expectation, result {
    ExpectFailure, StepFailed(..) ->
      run_commands(stack, [rollback_to_savepoint], statistics)
    ExpectFailure, StepReturned(..) ->
      run_commands(stack, [release_savepoint], statistics)
    ExpectRows(..), StepFailed(..) ->
      run_commands(stack, ["ROLLBACK", "BEGIN"], statistics)
    ExpectRows(..), StepReturned(..) -> statistics
  }
}

fn run_commands(
  stack: StackSession(raw_rows, field, failure),
  commands: List(String),
  statistics: Statistics,
) -> Statistics {
  fold(commands, statistics, fn(statistics, command) {
    case stack.run_command(command) {
      Ok(Nil) -> statistics
      Error(label) ->
        record_session_failure(statistics, command <> ": " <> label)
    }
  })
}

fn keep_rows(
  step: PlannedStep,
  stack: StackSession(raw_rows, field, failure),
  result: StepResult(raw_rows, failure),
  kept: Dict(Int, List(List(field))),
) -> Dict(Int, List(List(field))) {
  case step.keep_rows, result {
    True, StepReturned(rows:, ..) ->
      insert(kept, step.index, stack.row_fields(rows))
    True, StepFailed(..) | False, _result -> kept
  }
}
