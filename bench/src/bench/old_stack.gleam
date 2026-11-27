//// The old stack: pog over pgo, as the proxy uses it. pgo prepares each
//// statement, sends the parameters in binary and decodes each row.

import bench/calendar_values.{
  date_of_days, time_of_microseconds, timestamp_of_microseconds,
}
import bench/parameter_type.{type ParameterType, ArrayType, InetType}
import bench/session_replay.{
  type PlannedSession, type PlannedStep, type StackSession, type StepResult,
  type Window, StackSession, StepFailed, StepReturned, kept_field, replay_steps,
}
import bench/settings.{type ServerSettings, pog_config}
import bench/statistics.{type Statistics, record_session_failure}
import bench/workload.{
  type Parameter, type WorkloadValue, ArrayValue, BooleanValue, BytesValue,
  DateValue, FloatValue, Generated, IntegerValue, NullValue, Recorded, Reused,
  TextValue, TimeValue, TimestampValue,
}
import gleam/dict.{type Dict}
import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode.{dynamic}
import gleam/erlang/process.{type Name, type Pid}
import gleam/list.{fold, map, try_map}
import gleam/option.{type Option, None, Some}
import gleam/otp/actor.{type StartError}
import gleam/result.{map as map_ok, map_error, replace, try}
import pog.{
  type Connection, type Message, type Query, type QueryError,
  type TransactionError, type Value, ConnectionUnavailable, ConstraintViolated,
  PostgresqlError, QueryTimeout, Returned, TransactionQueryError,
  TransactionRolledBack, UnexpectedArgumentCount, UnexpectedArgumentType,
  UnexpectedResultType,
}

/// A running pool of the old stack: the handle of pog and the process of
/// the pgo pool's supervisor.
pub type OldPool {
  OldPool(connection: Connection, supervisor: Pid)
}

/// Why a step of the old stack failed.
pub type OldStepFailure {
  /// pog gave an error.
  QueryFailed(error: QueryError)
  /// The text of an `inet` value is not an address, so pgo cannot take it.
  InetUnencodable(text: String)
}

@external(erlang, "bench_ffi", "monotonic_nanoseconds")
fn monotonic_nanoseconds() -> Int

/// The fields of a pgo row, which is a tuple, as values that pgo takes
/// back as parameters.
@external(erlang, "erlang", "tuple_to_list")
fn tuple_fields(row: Dynamic) -> List(Value)

@external(erlang, "bench_ffi", "inet_value")
fn inet_value(text: String) -> Option(Value)

@external(erlang, "bench_ffi", "stop_process")
fn stop_process(pid: Pid, timeout_milliseconds: Int) -> Nil

/// Starts a pool of the old stack.
///
/// ## Parameters
///
/// - `server`: the server
/// - `pool_name`: a name from `process.new_name`, new for each pool
/// - `size`: the number of connections
/// - `application_name`: the `application_name` of each session
///
/// ## Returns
///
/// - `Ok(OldPool)`: the pool, whose connections connect in the background
/// - `Error(StartError)`: the pool did not start
pub fn start_old_pool(
  server: ServerSettings,
  pool_name: Name(Message),
  size: Int,
  application_name: String,
) -> Result(OldPool, StartError) {
  use started <- map_ok(
    pog.start(pog_config(server, pool_name, size, application_name)),
  )
  OldPool(connection: started.data, supervisor: started.pid)
}

/// Stops a pool of the old stack and waits until its processes are gone.
///
/// ## Parameters
///
/// - `pool`: the pool
///
/// ## Returns
///
/// `Nil`, once the pool is gone.
pub fn stop_old_pool(pool: OldPool) -> Nil {
  stop_process(pool.supervisor, 10_000)
}

/// Replays one session on a connection of the pool, inside a transaction
/// that is rolled back at its end: pog rolls it back because the callback
/// gives an error.
///
/// ## Parameters
///
/// - `pool`: the pool
/// - `session`: the planned session
/// - `window`: the measured window
/// - `deadline_milliseconds`: the timeout of each query
/// - `statistics`: the counts so far
///
/// ## Returns
///
/// The counts with this session.
pub fn replay_old_session(
  pool: OldPool,
  session: PlannedSession,
  window: Window,
  deadline_milliseconds: Int,
  statistics: Statistics,
) -> Statistics {
  let transaction =
    pog.transaction(pool.connection, fn(connection) {
      let stack = old_stack_session(connection, deadline_milliseconds)
      Error(replay_steps(session.steps, stack, window, statistics))
    })
  transaction_statistics(transaction, statistics)
}

fn transaction_statistics(
  transaction: Result(Statistics, TransactionError(Statistics)),
  statistics: Statistics,
) -> Statistics {
  case transaction {
    Error(TransactionRolledBack(replayed)) -> replayed
    Ok(committed) -> committed
    Error(TransactionQueryError(error)) ->
      record_session_failure(
        statistics,
        "transaction: " <> query_error_label(error),
      )
  }
}

fn old_stack_session(
  connection: Connection,
  deadline_milliseconds: Int,
) -> StackSession(List(Dynamic), Value, OldStepFailure) {
  StackSession(
    run_step: fn(step, kept) {
      run_old_step(connection, step, kept, deadline_milliseconds)
    },
    run_command: fn(command) {
      pog.query(command)
      |> pog.timeout(deadline_milliseconds)
      |> pog.execute(on: connection)
      |> replace(Nil)
      |> map_error(query_error_label)
    },
    row_fields: fn(rows) { map(rows, tuple_fields) },
    failure_label: old_failure_label,
    now: monotonic_nanoseconds,
  )
}

fn run_old_step(
  connection: Connection,
  step: PlannedStep,
  kept: Dict(Int, List(List(Value))),
  deadline_milliseconds: Int,
) -> StepResult(List(Dynamic), OldStepFailure) {
  let executed = {
    use values <- try(try_map(step.parameters, parameter_value(_, kept)))
    pog.query(step.sql)
    |> add_parameters(values)
    |> pog.returning(dynamic)
    |> pog.timeout(deadline_milliseconds)
    |> pog.execute(on: connection)
    |> map_error(QueryFailed)
  }
  case executed {
    Ok(Returned(count:, rows:)) -> StepReturned(count, rows)
    Error(failure) -> StepFailed(failure)
  }
}

fn add_parameters(query: Query(Nil), values: List(Value)) -> Query(Nil) {
  fold(values, query, pog.parameter)
}

fn parameter_value(
  parameter: Parameter,
  kept: Dict(Int, List(List(Value))),
) -> Result(Value, OldStepFailure) {
  case parameter.source {
    Reused(step:, row:, column:) ->
      reused_or_encoded(kept_field(kept, step, row, column), parameter)
    Generated | Recorded -> encode_parameter(parameter)
  }
}

fn reused_or_encoded(
  reused: Result(Value, Nil),
  parameter: Parameter,
) -> Result(Value, OldStepFailure) {
  case reused {
    Ok(value) -> Ok(value)
    Error(Nil) -> encode_parameter(parameter)
  }
}

// Values ----------------------------------------------------------------------

/// The pog value of a parameter.
///
/// ## Parameters
///
/// - `parameter`: the parameter
///
/// ## Returns
///
/// - `Ok(Value)`: the value, as pgo encodes it for the parameter's type
/// - `Error(InetUnencodable(text))`: an `inet` text that is not an address
pub fn encode_parameter(parameter: Parameter) -> Result(Value, OldStepFailure) {
  encode_value(parameter.parameter_type, parameter.value)
}

fn encode_value(
  parameter_type: ParameterType,
  value: WorkloadValue,
) -> Result(Value, OldStepFailure) {
  case value {
    NullValue -> Ok(pog.null())
    BooleanValue(value:) -> Ok(pog.bool(value))
    IntegerValue(value:) -> Ok(pog.int(value))
    FloatValue(value:) -> Ok(pog.float(value))
    TextValue(value:) -> text_value(parameter_type, value)
    BytesValue(value:) -> Ok(pog.bytea(value))
    DateValue(days_since_epoch:) ->
      Ok(pog.calendar_date(date_of_days(days_since_epoch)))
    TimeValue(microseconds_since_midnight:) ->
      Ok(
        pog.calendar_time_of_day(time_of_microseconds(
          microseconds_since_midnight,
        )),
      )
    TimestampValue(microseconds_since_epoch:) ->
      Ok(pog.timestamp(timestamp_of_microseconds(microseconds_since_epoch)))
    ArrayValue(elements:) -> array_value(parameter_type, elements)
  }
}

fn text_value(
  parameter_type: ParameterType,
  text: String,
) -> Result(Value, OldStepFailure) {
  case parameter_type {
    InetType -> inet_value(text) |> option_to_result(InetUnencodable(text))
    _other -> Ok(pog.text(text))
  }
}

fn option_to_result(
  value: Option(Value),
  error: OldStepFailure,
) -> Result(Value, OldStepFailure) {
  case value {
    Some(value) -> Ok(value)
    None -> Error(error)
  }
}

fn array_value(
  parameter_type: ParameterType,
  elements: List(WorkloadValue),
) -> Result(Value, OldStepFailure) {
  let element = case parameter_type {
    ArrayType(element:) -> element
    _other -> parameter_type
  }
  use values <- map_ok(try_map(elements, encode_value(element, _)))
  pog.array(fn(value) { value }, values)
}

// Failure labels --------------------------------------------------------------

fn old_failure_label(failure: OldStepFailure) -> String {
  case failure {
    QueryFailed(error:) -> query_error_label(error)
    InetUnencodable(..) -> "InetUnencodable"
  }
}

/// The label of a pog error, for the counts.
///
/// ## Parameters
///
/// - `error`: the error
///
/// ## Returns
///
/// The variant, with the SQLSTATE or the constraint.
pub fn query_error_label(error: QueryError) -> String {
  case error {
    ConstraintViolated(constraint:, ..) -> "ConstraintViolated " <> constraint
    PostgresqlError(code:, ..) -> "PostgresqlError " <> code
    UnexpectedArgumentCount(..) -> "UnexpectedArgumentCount"
    UnexpectedArgumentType(..) -> "UnexpectedArgumentType"
    UnexpectedResultType(..) -> "UnexpectedResultType"
    QueryTimeout -> "QueryTimeout"
    ConnectionUnavailable -> "ConnectionUnavailable"
  }
}
