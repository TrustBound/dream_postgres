//// The workload maker of method C: generated values, the pgbench way.
////
//// It walks each fixture file in order. A `TRUNCATE` becomes a reset
//// step. Each other query becomes a run step whose parameters have the
//// types that the server described. A parameter takes a value that an
//// earlier row of the same file returned when one fits its type, and a
//// generated value from the seed otherwise.
////
//// A value fits a `uuid` parameter when it is 16 bytes, and an `int2`,
//// `int4` or `int8` parameter when it is an integer in the type's range.
//// The parameters of other types are always generated. The newest values
//// come first: the first `uuid` parameter of a statement takes the newest
//// fitting value, the second one the value before it, and so on.

import bench/fixture.{
  type FixtureFile, type RecordedQuery, type RecordedResponse,
  type RecordedValue, RecordedBytes, RecordedFailure, RecordedInteger,
  RecordedSuccess,
}
import bench/generate.{generate_value}
import bench/parameter_type.{
  type ParameterType, BigIntegerType, IntegerType, SmallIntegerType, UuidType,
}
import bench/random.{type Random, new}
import bench/workload.{
  type Expectation, type Parameter, type SkipReason, type Step, type Workload,
  type WorkloadValue, BytesValue, ExpectFailure, ExpectRows, Generated, Header,
  IntegerValue, Parameter, ResetStep, Reused, RunStep, Session, SkippedStep,
  StatementNotDescribed, Workload, format_version,
}
import gleam/bit_array.{byte_size}
import gleam/dict.{type Dict, get}
import gleam/list.{
  append, drop, filter, filter_map, first, flatten, fold, index_map, length,
  reverse,
}
import gleam/result.{map as map_ok}
import gleam/string.{split_once, starts_with, trim_start, uppercase}

/// The name of this method in the workload header.
pub const method_name = "generated"

/// What the server said about a statement.
pub type StatementShape {
  /// The statement prepared, with these parameter types, in order.
  Described(parameter_types: List(ParameterType))
  /// The statement cannot be replayed.
  NotDescribed(reason: SkipReason)
}

/// A value of an earlier row that a parameter may reuse.
pub type Candidate {
  Candidate(step: Int, row: Int, column: Int, value: RecordedValue)
}

/// The state of the walk through one fixture file.
type SessionWalk {
  SessionWalk(steps: List(Step), candidates: List(Candidate), random: Random)
}

/// Makes the workload of a list of fixture files.
///
/// ## Parameters
///
/// - `fixtures`: the fixture files, in the order to replay them
/// - `shapes`: the shape of each statement, by its SQL
/// - `seed`: the seed of the generated values
/// - `fixture_directory`: where the fixture files came from, for the
///   header
///
/// ## Returns
///
/// The workload: one session for each fixture file.
pub fn make_workload(
  fixtures: List(FixtureFile),
  shapes: Dict(String, StatementShape),
  seed: Int,
  fixture_directory: String,
) -> Workload {
  let #(sessions, _random) =
    fold(fixtures, #([], new(seed)), fn(made, fixture) {
      let #(sessions, random) = made
      let walk = make_session_steps(fixture.queries, shapes, random)
      #([Session(fixture.name, reverse(walk.steps)), ..sessions], walk.random)
    })
  Workload(
    header: Header(
      format_version:,
      method: method_name,
      seed:,
      fixture_directory:,
    ),
    sessions: reverse(sessions),
  )
}

fn make_session_steps(
  queries: List(RecordedQuery),
  shapes: Dict(String, StatementShape),
  random: Random,
) -> SessionWalk {
  queries
  |> index_map(fn(query, index) { #(index, query) })
  |> fold(SessionWalk([], [], random), fn(walk, numbered_query) {
    let #(index, query) = numbered_query
    walk_query(walk, index, query, shapes)
  })
}

fn walk_query(
  walk: SessionWalk,
  index: Int,
  query: RecordedQuery,
  shapes: Dict(String, StatementShape),
) -> SessionWalk {
  case is_reset(query.sql), get(shapes, query.sql) {
    True, _shape -> add_step(walk, ResetStep(query.sql))
    False, Error(Nil) ->
      add_step(walk, SkippedStep(query.sql, StatementNotDescribed))
    False, Ok(NotDescribed(reason:)) ->
      add_step(walk, SkippedStep(query.sql, reason))
    False, Ok(Described(parameter_types:)) ->
      walk_run_step(walk, index, query, parameter_types)
  }
}

fn add_step(walk: SessionWalk, step: Step) -> SessionWalk {
  SessionWalk(..walk, steps: [step, ..walk.steps])
}

fn walk_run_step(
  walk: SessionWalk,
  index: Int,
  query: RecordedQuery,
  parameter_types: List(ParameterType),
) -> SessionWalk {
  let #(parameters, random) =
    fill_parameters(parameter_types, walk.candidates, walk.random)
  let step = RunStep(query.sql, parameters, expectation(query.response))
  SessionWalk(
    steps: [step, ..walk.steps],
    candidates: append(row_candidates(index, query.response), walk.candidates),
    random:,
  )
}

/// Whether a statement is a reset between tests: a `TRUNCATE`, after any
/// leading comment lines.
///
/// ## Parameters
///
/// - `sql`: the statement
///
/// ## Returns
///
/// `True` for a `TRUNCATE`.
pub fn is_reset(sql: String) -> Bool {
  sql |> without_leading_comments |> uppercase |> starts_with("TRUNCATE")
}

fn without_leading_comments(sql: String) -> String {
  let trimmed = trim_start(sql)
  case starts_with(trimmed, "--") {
    True -> without_leading_comments(after_first_line(trimmed))
    False -> trimmed
  }
}

fn after_first_line(text: String) -> String {
  case split_once(text, "\n") {
    Ok(#(_line, rest)) -> rest
    Error(Nil) -> ""
  }
}

fn expectation(response: RecordedResponse) -> Expectation {
  case response {
    RecordedSuccess(count:, ..) -> ExpectRows(count)
    RecordedFailure(..) -> ExpectFailure
  }
}

/// The values of a response that later parameters may reuse, newest
/// first: the rows in order, and in each row the columns in order.
///
/// ## Parameters
///
/// - `step`: the index of the step in its session
/// - `response`: the recorded response of the step
///
/// ## Returns
///
/// The candidates. A failed step gives none.
pub fn row_candidates(
  step: Int,
  response: RecordedResponse,
) -> List(Candidate) {
  case response {
    RecordedFailure(..) -> []
    RecordedSuccess(rows:, ..) ->
      rows
      |> index_map(fn(row, row_index) {
        index_map(row, fn(value, column) {
          Candidate(step:, row: row_index, column:, value:)
        })
      })
      |> flatten
  }
}

/// Fills the parameters of a statement, in order.
///
/// ## Parameters
///
/// - `parameter_types`: the types of the parameters
/// - `candidates`: the values of earlier rows, newest first
/// - `random`: the generator
///
/// ## Returns
///
/// The parameters and the next state of the generator.
pub fn fill_parameters(
  parameter_types: List(ParameterType),
  candidates: List(Candidate),
  random: Random,
) -> #(List(Parameter), Random) {
  let #(filled, _earlier_types, random) =
    fold(parameter_types, #([], [], random), fn(state, parameter_type) {
      let #(filled, earlier_types, random) = state
      let same_type_before =
        earlier_types
        |> filter(fn(earlier) { earlier == parameter_type })
        |> length
      let #(parameter, random) =
        fill_parameter(parameter_type, same_type_before, candidates, random)
      #([parameter, ..filled], [parameter_type, ..earlier_types], random)
    })
  #(reverse(filled), random)
}

fn fill_parameter(
  parameter_type: ParameterType,
  same_type_before: Int,
  candidates: List(Candidate),
  random: Random,
) -> #(Parameter, Random) {
  let reusable =
    candidates
    |> filter_map(fn(candidate) {
      reuse_value(parameter_type, candidate.value)
      |> map_ok(fn(value) {
        Parameter(
          parameter_type:,
          value:,
          source: Reused(candidate.step, candidate.row, candidate.column),
        )
      })
    })
    |> drop(same_type_before)
    |> first
  case reusable {
    Ok(parameter) -> #(parameter, random)
    Error(Nil) -> {
      let #(value, random) = generate_value(parameter_type, random)
      #(Parameter(parameter_type, value, Generated), random)
    }
  }
}

/// The workload value of a recorded value, when it fits a parameter type.
///
/// ## Parameters
///
/// - `parameter_type`: the type of the parameter
/// - `value`: the recorded value
///
/// ## Returns
///
/// - `Ok(WorkloadValue)`: the value, for 16 bytes and a `uuid`, and for
///   an integer in the range of an `int2`, `int4` or `int8`
/// - `Error(Nil)`: the value does not fit
pub fn reuse_value(
  parameter_type: ParameterType,
  value: RecordedValue,
) -> Result(WorkloadValue, Nil) {
  case parameter_type, value {
    UuidType, RecordedBytes(value:) ->
      accept(byte_size(value) == 16, BytesValue(value))
    SmallIntegerType, RecordedInteger(value:) ->
      accept(value >= -32_768 && value <= 32_767, IntegerValue(value))
    IntegerType, RecordedInteger(value:) ->
      accept(
        value >= -2_147_483_648 && value <= 2_147_483_647,
        IntegerValue(value),
      )
    BigIntegerType, RecordedInteger(value:) ->
      accept(
        value >= -9_223_372_036_854_775_808
          && value <= 9_223_372_036_854_775_807,
        IntegerValue(value),
      )
    _type, _value -> Error(Nil)
  }
}

fn accept(fitting: Bool, value: WorkloadValue) -> Result(WorkloadValue, Nil) {
  case fitting {
    True -> Ok(value)
    False -> Error(Nil)
  }
}
