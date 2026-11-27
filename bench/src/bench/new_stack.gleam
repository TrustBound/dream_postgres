//// The new stack: this repository's driver, its pool and its connections.
//// Parameters go in text format, and results come back in text format.

import bench/calendar_values.{
  date_of_days, date_text, time_of_microseconds, time_text, timestamp_text,
}
import bench/parameter_type.{
  type ParameterType, ArrayType, TimestampWithTimeZoneType, UuidType,
}
import bench/session_replay.{
  type PlannedSession, type PlannedStep, type StackSession, type StepResult,
  type Window, StackSession, StepFailed, StepReturned, kept_field, replay_steps,
}
import bench/settings.{
  type ServerSettings, type SettingsError, connection_config,
}
import bench/statistics.{type Statistics, record_session_failure}
import bench/workload.{
  type Parameter, type WorkloadValue, ArrayValue, BooleanValue, BytesValue,
  DateValue, FloatValue, Generated, IntegerValue, NullValue, Recorded, Reused,
  TextValue, TimeValue, TimestampValue,
}
import dream_postgres/driver/connection.{
  type ConnectError, type Connection, type ConnectionEnd, type LossReason,
  type RequestFailure, type RunError, type ScriptError, ClosedAfterDeadline,
  ConnectionEnded, ConnectionLost, ConnectionProcessDown, DeadlinePassed,
  LoginRefused, LoginRequiresTls, LoginSendFailed, LoginSocketFailed,
  LoginUndecodable, ProtocolViolation, RunCopyRefused, RunFailed,
  RunNotConnected, RunRefused, RunStatementChanged, RunUnencodable,
  ScriptCopyRefused, ScriptFailed, ScriptNotConnected, ScriptRefused,
  ScriptRequestFailed, ScriptUnencodable, ServerEndedConnection,
  ServerStoppedReading, SetupExited, SetupTimedOut, SocketFailed,
  TransportRefused, run, run_script, statement,
}
import dream_postgres/driver/pool.{
  type HoldError, type Pool, type StartError, ConnectFailed, HoldDeadlinePassed,
  NoDatabase, PoolConfig, PoolStopped, hold, start as start_pool,
}
import dream_postgres/internal/cell.{type Cell, Null, Text}
import gleam/bit_array.{base16_encode, from_string}
import gleam/bool.{to_string as boolean_to_string}
import gleam/dict.{type Dict}
import gleam/float.{to_string as float_to_string}
import gleam/int.{to_string as integer_to_string}
import gleam/list.{map}
import gleam/option.{None}
import gleam/result.{lazy_unwrap, map_error, replace, try}
import gleam/string.{join, lowercase, replace as replace_text, slice}

/// Why a pool of the new stack did not start.
pub type NewStackStartError {
  NewStackSettingsRefused(error: SettingsError)
  NewPoolRefused(error: StartError)
}

/// The monotonic clock, in nanoseconds.
@external(erlang, "bench_ffi", "monotonic_nanoseconds")
fn monotonic_nanoseconds() -> Int

/// Starts a pool of the new stack.
///
/// ## Parameters
///
/// - `server`: the server
/// - `size`: the number of connections
/// - `application_name`: the `application_name` of each session
///
/// ## Returns
///
/// - `Ok(Pool(Nil))`: the pool, whose connections connect in the
///   background
/// - `Error(NewStackStartError)`: the settings are not valid, or the pool
///   did not start
pub fn start_new_pool(
  server: ServerSettings,
  size: Int,
  application_name: String,
) -> Result(Pool(Nil), NewStackStartError) {
  use config <- try(
    connection_config(server, application_name, None)
    |> map_error(NewStackSettingsRefused),
  )
  start_pool(
    PoolConfig(
      connection: config,
      attachment: Nil,
      events: None,
      health_check_interval_milliseconds: 30_000,
      health_check_deadline_milliseconds: 5000,
      rollback_deadline_milliseconds: 5000,
      shutdown_deadline_milliseconds: 5000,
    ),
    size,
  )
  |> map_error(NewPoolRefused)
}

/// Replays one session on a connection of the pool, inside a transaction
/// that is rolled back at its end.
///
/// ## Parameters
///
/// - `pool`: the pool
/// - `session`: the planned session
/// - `window`: the measured window
/// - `deadline_milliseconds`: the deadline of each request and of the
///   hold
/// - `statistics`: the counts so far
///
/// ## Returns
///
/// The counts with this session.
pub fn replay_new_session(
  pool: Pool(Nil),
  session: PlannedSession,
  window: Window,
  deadline_milliseconds: Int,
  statistics: Statistics,
) -> Statistics {
  let held =
    hold(pool, deadline_milliseconds, fn(connection) {
      replay_in_transaction(
        connection,
        session,
        window,
        deadline_milliseconds,
        statistics,
      )
    })
  case held {
    Ok(statistics) -> statistics
    Error(error) -> record_session_failure(statistics, hold_error_label(error))
  }
}

fn replay_in_transaction(
  connection: Connection,
  session: PlannedSession,
  window: Window,
  deadline_milliseconds: Int,
  statistics: Statistics,
) -> Statistics {
  let stack = new_stack_session(connection, deadline_milliseconds)
  case stack.run_command("BEGIN") {
    Error(label) -> record_session_failure(statistics, "BEGIN: " <> label)
    Ok(Nil) ->
      replay_steps(session.steps, stack, window, statistics)
      |> roll_back(stack.run_command)
  }
}

fn roll_back(
  statistics: Statistics,
  run_command: fn(String) -> Result(Nil, String),
) -> Statistics {
  case run_command("ROLLBACK") {
    Ok(Nil) -> statistics
    Error(label) -> record_session_failure(statistics, "ROLLBACK: " <> label)
  }
}

fn new_stack_session(
  connection: Connection,
  deadline_milliseconds: Int,
) -> StackSession(List(List(Cell)), Cell, RunError) {
  StackSession(
    run_step: fn(step, kept) {
      run_new_step(connection, step, kept, deadline_milliseconds)
    },
    run_command: fn(command) {
      run_script(connection, statement(command), deadline_milliseconds)
      |> replace(Nil)
      |> map_error(script_error_label)
    },
    row_fields: fn(rows) { rows },
    failure_label: run_error_label,
    now: monotonic_nanoseconds,
  )
}

fn run_new_step(
  connection: Connection,
  step: PlannedStep,
  kept: Dict(Int, List(List(Cell))),
  deadline_milliseconds: Int,
) -> StepResult(List(List(Cell)), RunError) {
  let cells = map(step.parameters, parameter_cell(_, kept))
  case run(connection, statement(step.sql), cells, [], deadline_milliseconds) {
    Ok(outcome) -> StepReturned(outcome.result.count, outcome.result.rows)
    Error(error) -> StepFailed(error)
  }
}

fn parameter_cell(
  parameter: Parameter,
  kept: Dict(Int, List(List(Cell))),
) -> Cell {
  case parameter.source {
    Reused(step:, row:, column:) ->
      kept_field(kept, step, row, column)
      |> lazy_unwrap(fn() { encode_parameter(parameter) })
    Generated | Recorded -> encode_parameter(parameter)
  }
}

// Text format -----------------------------------------------------------------

/// The cell of a parameter, in text format.
///
/// ## Parameters
///
/// - `parameter`: the parameter
///
/// ## Returns
///
/// `Null` for a null value, and the PostgreSQL text form of the value
/// otherwise.
pub fn encode_parameter(parameter: Parameter) -> Cell {
  case parameter.value {
    NullValue -> Null
    _value ->
      Text(from_string(value_text(parameter.parameter_type, parameter.value)))
  }
}

/// The PostgreSQL text form of a value of a type.
///
/// ## Parameters
///
/// - `parameter_type`: the type, which picks the form of bytes and
///   timestamps
/// - `value`: the value
///
/// ## Returns
///
/// The text, for example `t`, `2025-03-07`, `\x00ff` or `{"a","b"}`.
pub fn value_text(
  parameter_type: ParameterType,
  value: WorkloadValue,
) -> String {
  case value {
    NullValue -> "NULL"
    BooleanValue(value:) -> boolean_text(value)
    IntegerValue(value:) -> integer_to_string(value)
    FloatValue(value:) -> float_to_string(value)
    TextValue(value:) -> value
    BytesValue(value:) -> bytes_text(parameter_type, value)
    DateValue(days_since_epoch:) -> date_text(date_of_days(days_since_epoch))
    TimeValue(microseconds_since_midnight:) ->
      time_text(time_of_microseconds(microseconds_since_midnight))
    TimestampValue(microseconds_since_epoch:) ->
      timestamp_value_text(parameter_type, microseconds_since_epoch)
    ArrayValue(elements:) -> array_text(element_type(parameter_type), elements)
  }
}

fn boolean_text(value: Bool) -> String {
  case value {
    True -> "t"
    False -> "f"
  }
}

fn bytes_text(parameter_type: ParameterType, bytes: BitArray) -> String {
  case parameter_type {
    UuidType -> uuid_text(bytes)
    _other -> "\\x" <> lowercase(base16_encode(bytes))
  }
}

/// The text form of a UUID, for example
/// `0f4f2c4e-6a1b-4c2d-9e3f-a1b2c3d4e5f6`.
fn uuid_text(bytes: BitArray) -> String {
  let hexadecimal = lowercase(base16_encode(bytes))
  [#(0, 8), #(8, 4), #(12, 4), #(16, 4), #(20, 12)]
  |> map(fn(part) { slice(hexadecimal, part.0, part.1) })
  |> join("-")
}

fn timestamp_value_text(
  parameter_type: ParameterType,
  microseconds_since_epoch: Int,
) -> String {
  case parameter_type {
    TimestampWithTimeZoneType ->
      timestamp_text(microseconds_since_epoch) <> "+00"
    _other -> timestamp_text(microseconds_since_epoch)
  }
}

fn element_type(parameter_type: ParameterType) -> ParameterType {
  case parameter_type {
    ArrayType(element:) -> element
    _other -> parameter_type
  }
}

fn array_text(element: ParameterType, elements: List(WorkloadValue)) -> String {
  "{" <> join(map(elements, array_element_text(element, _)), ",") <> "}"
}

fn array_element_text(element: ParameterType, value: WorkloadValue) -> String {
  case value {
    NullValue -> "NULL"
    ArrayValue(..) -> value_text(element, value)
    _scalar -> quoted(value_text(element, value))
  }
}

fn quoted(text: String) -> String {
  "\""
  <> text |> replace_text("\\", "\\\\") |> replace_text("\"", "\\\"")
  <> "\""
}

// Failure labels --------------------------------------------------------------

/// The label of a failed step, for the counts.
///
/// ## Parameters
///
/// - `error`: the error of `run`
///
/// ## Returns
///
/// The variant, with the SQLSTATE of a refusal.
pub fn run_error_label(error: RunError) -> String {
  case error {
    RunFailed(failure:) -> "RunFailed " <> request_failure_label(failure)
    RunNotConnected(error:) -> "RunNotConnected " <> connect_error_label(error)
    RunUnencodable(..) -> "RunUnencodable"
    RunRefused(report:, ..) -> "RunRefused " <> report.code
    RunCopyRefused -> "RunCopyRefused"
    RunStatementChanged(..) -> "RunStatementChanged"
  }
}

/// The label of a failed script, for the counts.
///
/// ## Parameters
///
/// - `error`: the error of `run_script`
///
/// ## Returns
///
/// The variant, with the SQLSTATE of a refusal.
pub fn script_error_label(error: ScriptError) -> String {
  case error {
    ScriptRequestFailed(failure:) ->
      "ScriptRequestFailed " <> request_failure_label(failure)
    ScriptNotConnected(error:) ->
      "ScriptNotConnected " <> connect_error_label(error)
    ScriptUnencodable(..) -> "ScriptUnencodable"
    ScriptRefused(report:, ..) -> "ScriptRefused " <> report.code
    ScriptFailed(report:, ..) -> "ScriptFailed " <> report.code
    ScriptCopyRefused(..) -> "ScriptCopyRefused"
  }
}

/// The label of a failed hold, for the counts.
///
/// ## Parameters
///
/// - `error`: the error of `pool.hold`
///
/// ## Returns
///
/// The variant.
pub fn hold_error_label(error: HoldError) -> String {
  case error {
    HoldDeadlinePassed -> "HoldDeadlinePassed"
    ConnectFailed(error:) -> "ConnectFailed " <> connect_error_label(error)
    PoolStopped -> "PoolStopped"
    NoDatabase -> "NoDatabase"
  }
}

/// The label of a request failure.
///
/// ## Parameters
///
/// - `failure`: the failure
///
/// ## Returns
///
/// The variant and its reason.
pub fn request_failure_label(failure: RequestFailure) -> String {
  case failure {
    ConnectionProcessDown -> "ConnectionProcessDown"
    DeadlinePassed(cancelled:) ->
      "DeadlinePassed cancelled=" <> boolean_to_string(cancelled)
    ConnectionEnded(end:) -> "ConnectionEnded " <> connection_end_label(end)
  }
}

fn connection_end_label(end: ConnectionEnd) -> String {
  case end {
    ConnectionLost(reason:) -> "ConnectionLost " <> loss_reason_label(reason)
    ServerEndedConnection(report:) -> "ServerEndedConnection " <> report.code
    ProtocolViolation(..) -> "ProtocolViolation"
  }
}

fn loss_reason_label(reason: LossReason) -> String {
  case reason {
    SocketFailed(..) -> "SocketFailed"
    ServerStoppedReading -> "ServerStoppedReading"
    ClosedAfterDeadline -> "ClosedAfterDeadline"
  }
}

fn connect_error_label(error: ConnectError) -> String {
  case error {
    TransportRefused(..) -> "TransportRefused"
    LoginSocketFailed(..) -> "LoginSocketFailed"
    LoginSendFailed(..) -> "LoginSendFailed"
    LoginRequiresTls -> "LoginRequiresTls"
    LoginRefused(..) -> "LoginRefused"
    LoginUndecodable(..) -> "LoginUndecodable"
    SetupTimedOut -> "SetupTimedOut"
    SetupExited -> "SetupExited"
  }
}
