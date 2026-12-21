//// A connection process: one gleam_otp actor that owns one socket to a
//// PostgreSQL server for its whole life.
////
//// The process connects and logs in when it starts. After that it runs one
//// request at a time with the pure steps of `driver/query/step`, over the
//// socket of `driver/transport`, and gives the result back as cells of
//// bytes: the caller decodes them in its own process. Requests that come
//// while one runs wait in order.
////
//// The socket sends each of its messages to the process, so a close by
//// the server is seen at once, also while the connection is idle. When the
//// connection is lost, the process tells the subscriber of its events,
//// fails the requests that wait, and connects again with a backoff that
//// doubles from the first delay up to the longest one.
////
//// A caller that crashes or stops waiting never leaves the connection in
//// an unknown state: the process reads each answer to its end, whether a
//// caller still waits for it or not. A reply that comes after the caller
//// stopped waiting is dropped and never reaches the caller's mailbox.
////
//// A COPY streams its rows between the caller's process and the socket:
//// `copy_from` sends each chunk of the caller to the socket before the
//// caller makes the next one, and `copy_to` reads the next row from the
//// socket only after the caller took the last one. The caller's process
//// makes and reads the data; the connection process keeps the socket. The
//// connection serves its COPY caller only, up to the end of the COPY.
////
//// Messages that the server sends between requests are kept, not dropped:
//// a parameter change updates `server_parameter`, and a notice or a
//// notification goes with the outcome of the next request.
////
//// This module starts and stops a connection process. Its parts live in the
//// modules of `connection/`: one for each protocol or lifecycle concern, such
//// as `startup`, `simple_query`, `extended_query`, `copy_caller`, `cancel`
//// and `reconnection`.
////
//// This module is internal to Dream Postgres.

import dream_postgres/internal/driver/connection/call.{
  type Connection, Connection, call, run_process_request,
}
import dream_postgres/internal/driver/connection/event.{
  type ConnectError, SetupExited, SetupTimedOut,
}
import dream_postgres/internal/driver/connection/message_loop.{handle_message}
import dream_postgres/internal/driver/connection/process_message.{
  type Message, CallerDown, ExitSignal, OpenAttempt, OpenRequest, SocketMessage,
  StopRequest,
}
import dream_postgres/internal/driver/connection/reply.{
  CallDeadlinePassed, CallProcessDown, run_process_call_until_answer,
}
import dream_postgres/internal/driver/connection/session_state.{new_state}
import dream_postgres/internal/driver/connection/settings.{type ConnectionConfig}
import dream_postgres/internal/driver/connection/state.{type State}
import dream_postgres/internal/driver/connection/tracing.{span_target}
import dream_postgres/internal/driver/deadline.{Within}
import dream_postgres/internal/driver/login/login_config.{session_text}
import gleam/erlang/process.{
  type Subject, new_selector, select, select_monitors, select_other,
  select_trapped_exits, self, send, trap_exits,
}
import gleam/otp/actor.{
  type Initialised, type StartError, type Started, InitExited, InitFailed,
  InitTimeout, initialised, new_with_initialiser, on_message, returning,
  selecting,
}
import gleam/otp/supervision.{type ChildSpecification, worker}
import gleam/result.{map, map_error, replace, try, unwrap}

// Starting and stopping -------------------------------------------------------

/// Starts a connection process, linked to the caller, and waits until it
/// connected and logged in.
///
/// ## Parameters
///
/// - `config`: the server, the login and the reconnect settings
///
/// ## Returns
///
/// - `Ok(Connection)`: the process is connected and ready
/// - `Error(ConnectError)`: the connect or the login failed. No process
///   stays.
pub fn start(
  config: ConnectionConfig(text),
) -> Result(Connection(text), ConnectError(text)) {
  start_process(config) |> map(started_connection)
}

/// The error of a process that did not start, before it did any I/O.
///
/// ## Parameters
///
/// - `error`: the start error of gleam_otp
///
/// ## Returns
///
/// `SetupTimedOut` when the VM did not run the new process within the
/// setup timeout, and `SetupExited` when it exited while it started.
///
/// It is public so that its tests can give it each start error directly.
/// No portable real path gives any of them: the initialiser does no I/O
/// and always returns `Ok`, so `InitFailed` and `InitExited` cannot come
/// from it, and `InitTimeout` needs a VM too busy to run a new process
/// within the setup timeout.
pub fn start_failure(error: StartError) -> ConnectError(text) {
  case error {
    InitTimeout -> SetupTimedOut
    InitFailed(_) | InitExited(_) -> SetupExited
  }
}

/// The process as a child of a gleam_otp supervisor.
///
/// ## Parameters
///
/// - `config`: the server, the login and the reconnect settings
///
/// ## Returns
///
/// A worker child that starts the process with `config`. The start does
/// not wait for the server: the process connects after it, and a failed
/// attempt is tried again after the reconnect backoff, so a server that is
/// down never fails the supervisor. Until the first login, requests fail
/// as not connected, for example with `RunNotConnected`, and the
/// subscriber gets `ConnectFailed` for each failed attempt. The supervisor's shutdown makes the process send
/// Terminate before it stops.
///
/// db_connection does the same: its `init` returns at once and connects
/// in the next event, and a failed connect is logged and tried again after
/// its backoff (db_connection 2.8.1, `DBConnection.Connection`).
pub fn supervised(
  config: ConnectionConfig(text),
) -> ChildSpecification(Connection(text)) {
  worker(fn() { start_child(config) })
}

/// Stops the process: it sends Terminate to the server and closes the
/// socket.
///
/// ## Parameters
///
/// - `connection`: the connection to stop
///
/// ## Returns
///
/// `Nil`, also when the process is gone already.
pub fn stop(connection: Connection(text)) -> Nil {
  call(StopRequest, Within(5000), connection) |> unwrap(Nil)
}

fn started_connection(started: Started(Connection(text))) -> Connection(text) {
  started.data
}

/// Starts the process, then asks it to connect and log in. The start of
/// the process does no I/O, and the process answers the open by the end of
/// its own setup deadline, with the session or `SetupTimedOut`. So the
/// starter waits for that answer with a monitor and no timer of its own:
/// no second timer can end a start that the process completed.
fn start_process(
  config: ConnectionConfig(text),
) -> Result(Started(Connection(text)), ConnectError(text)) {
  use started <- try(
    new_with_initialiser(config.setup_timeout_milliseconds, initialise(
      _,
      config,
    ))
    |> on_message(handle_message)
    |> actor.start
    |> map_error(start_failure),
  )
  start_connection_process(started.data) |> replace(started)
}

fn start_connection_process(
  connection: Connection(text),
) -> Result(Nil, ConnectError(text)) {
  case
    run_process_call_until_answer(connection.pid, run_process_request(
      OpenRequest,
      _,
      connection,
    ))
  {
    Ok(opened) -> opened
    // This unbounded call has no deadline of its own. A missing
    // reply means the process exited before it answered.
    Error(CallProcessDown) | Error(CallDeadlinePassed) -> Error(SetupExited)
  }
}

fn start_child(
  config: ConnectionConfig(text),
) -> Result(Started(Connection(text)), StartError) {
  new_with_initialiser(config.setup_timeout_milliseconds, start_opening(
    _,
    config,
  ))
  |> on_message(handle_message)
  |> actor.start
}

/// Sets up the process with no I/O: the open comes as its first request.
fn initialise(
  subject: Subject(Message(text)),
  config: ConnectionConfig(text),
) -> Result(Initialised(State(text), Message(text), Connection(text)), String) {
  trap_exits(True)
  let state = new_state(config, subject)
  let selector =
    new_selector()
    |> select(subject)
    |> select_trapped_exits(ExitSignal)
    |> select_monitors(CallerDown)
    |> select_other(SocketMessage)
  initialised(state)
  |> selecting(selector)
  |> returning(Connection(
    subject:,
    pid: self(),
    reply_margin_milliseconds: config.cancel_timeout_milliseconds
      + config.setup_timeout_milliseconds,
    span_target: span_target(config),
    session_text: session_text(config.login),
  ))
  |> Ok
}

fn start_opening(subject, config) {
  send(subject, OpenAttempt(0, 0))
  initialise(subject, config)
}
