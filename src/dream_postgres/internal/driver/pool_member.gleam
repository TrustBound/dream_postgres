//// A pool member: one gleam_otp actor that owns one connection process of a
//// pool, under the pool's supervisor.
////
//// The member starts its connection process, and starts it again with the
//// backoff of the connection settings while the start fails. It receives
//// the events of its connection, and tells its pool of each change in a
//// report. It also does the work that a pool must not do in its own
//// process, because that work waits for the server: the rollback of a
//// connection that comes back inside a transaction, and the health check
//// of an idle connection. When that work fails, the member stops the
//// connection and starts a new one, so a broken connection is replaced and
//// never handed out again.
////
//// The member traps exits. The exit of its supervisor stops the
//// connection with a Terminate, then the member. The abnormal exit of its
//// connection process makes the member start a new one. A normal exit is
//// one that the member or a caller asked for, and changes nothing by
//// itself.
////
//// This module is internal to Dream Postgres.

import dream_postgres/internal/driver/connection
import dream_postgres/internal/driver/connection/backoff.{create_backoff_wait}
import dream_postgres/internal/driver/connection/call.{type Connection}
import dream_postgres/internal/driver/connection/event.{
  type ConnectError, type ConnectionEnd, type ConnectionEvent, ConnectFailed,
  Connected, Disconnected, ReconnectFailed, Reconnected,
}
import dream_postgres/internal/driver/connection/request_failure.{
  FixedStatementAnswerUnexpected, FixedStatementFailed,
  FixedStatementNotConnected, FixedStatementRefused, SettleFailed,
  SettleNotConnected,
}
import dream_postgres/internal/driver/connection/settings.{
  type ConnectionConfig, ConnectionConfig,
}
import dream_postgres/internal/driver/connection/simple_query.{
  run_transaction_rollback, validate_connection_health,
}
import dream_postgres/internal/driver/connection/status.{
  get_settled_transaction_status,
}
import dream_postgres/internal/driver/deadline.{Within}
import dream_postgres/internal/driver/message.{
  Idle, InFailedTransaction, InTransaction,
}
import dream_postgres/internal/driver/sink.{
  type Delivery, Delivered, MapFailed, deliver, to,
}
import gleam/erlang/process.{
  type ExitMessage, type ExitReason, type Pid, type Subject, ExitMessage, Normal,
  new_selector, new_subject, receive, select, select_map, select_trapped_exits,
  self, send, send_after, trap_exits,
}
import gleam/function.{identity}
import gleam/option.{type Option, None, Some, map}
import gleam/otp/actor.{
  type Initialised, type Next, type StartError, type Started, continue,
  initialised, new_with_initialiser, on_message, returning, selecting, stop,
}
import gleam/otp/supervision.{
  type ChildSpecification, Transient, restart, worker,
}

// Types -----------------------------------------------------------------------

/// What a member needs, the same for each member of a pool.
pub type MemberConfig {
  MemberConfig(
    /// The settings of the connection process. Its `events` sink gets
    /// every event of each connection process of the member: a replacement
    /// starts with its own `Connected`. The member sends each event to it,
    /// and drops it when its map crashes.
    connection: ConnectionConfig(String),
    /// The longest time that the query of a health check may take.
    health_check_deadline_milliseconds: Int,
    /// The longest time that the reset of a returned connection may take:
    /// the wait for its last request, then again for its rollback.
    rollback_deadline_milliseconds: Int,
  )
}

/// What a member tells its pool. Each report names the member's slot: its
/// place in the pool, the same after a restart of the member.
pub type MemberReport {
  /// The member process started. It has no connection process yet.
  MemberStarted(slot: Int, member: Member)
  /// A new connection process is connected and idle, outside any
  /// transaction.
  MemberConnected(slot: Int, connection: Connection(String))
  /// The connection that the pool gave to a rollback or a health check is
  /// idle again, outside any transaction.
  MemberReady(slot: Int)
  /// The connection lost its session with the server, for `error`. Its
  /// process connects again.
  SessionLost(slot: Int, error: ConnectionEnd(String))
  /// The connection connected and logged in again after a loss.
  SessionBack(slot: Int)
  /// A start of a connection process, or a reconnect of the connection,
  /// failed.
  MemberConnectFailed(slot: Int, error: ConnectError(String))
  /// The member stopped its connection process, or the process exited.
  /// The member starts a new one.
  MemberReplacing(slot: Int)
}

/// A member process.
pub opaque type Member {
  Member(subject: Subject(Message), pid: Pid)
}

type Message {
  Connect(attempt: Int, previous_wait_milliseconds: Int)
  Reset(connection: Connection(String))
  CheckHealth(connection: Connection(String))
  EventReceived(event: ConnectionEvent(String))
  ExitReceived(exit: ExitMessage)
}

type State {
  State(
    slot: Int,
    config: MemberConfig,
    reports: Subject(MemberReport),
    subject: Subject(Message),
    /// The subject that the connection process sends its events to.
    events: Subject(ConnectionEvent(String)),
    /// The supervisor that started the member.
    parent: Pid,
    /// The connection process, while the member has one.
    connection: Option(Connection(String)),
  )
}

// Starting --------------------------------------------------------------------

/// The member of one slot, as a child of the pool's supervisor.
///
/// ## Parameters
///
/// - `slot`: the member's place in the pool
/// - `config`: the connection and the deadlines of the member's work
/// - `reports`: the pool's subject for the member's reports
///
/// ## Returns
///
/// A transient worker child: the supervisor starts it again only after an
/// abnormal exit. The supervisor's shutdown makes the member stop its
/// connection with a Terminate.
pub fn supervised(
  slot: Int,
  config: MemberConfig,
  reports: Subject(MemberReport),
) -> ChildSpecification(Member) {
  worker(fn() { start(slot, config, reports) })
  |> restart(Transient)
}

// Requests of the pool ----------------------------------------------------------

/// The process of the member, for the pool's monitor.
///
/// ## Parameters
///
/// - `member`: the member
///
/// ## Returns
///
/// The member's process ID.
pub fn get_pid(member: Member) -> Pid {
  member.pid
}

/// Asks the member to make a returned connection ready for reuse: a
/// connection inside a transaction gets a ROLLBACK. The member reports
/// `MemberReady`, or replaces the connection when the rollback fails.
///
/// ## Parameters
///
/// - `member`: the member
/// - `connection`: the member's connection, which no caller holds
///
/// ## Returns
///
/// `Nil` at once. The member does the work in its own process.
pub fn reset(member: Member, connection: Connection(String)) -> Nil {
  send(member.subject, Reset(connection))
}

/// Asks the member to run the health check query on an idle connection.
/// The member reports `MemberReady`, or replaces the connection when the
/// query fails or passes its deadline.
///
/// ## Parameters
///
/// - `member`: the member
/// - `connection`: the member's connection, which no caller holds
///
/// ## Returns
///
/// `Nil` at once. The member does the work in its own process.
pub fn validate_health(member: Member, connection: Connection(String)) -> Nil {
  send(member.subject, CheckHealth(connection))
}

/// Starts the member. The supervisor calls it in its own process, so the
/// caller is the member's parent.
fn start(
  slot: Int,
  config: MemberConfig,
  reports: Subject(MemberReport),
) -> Result(Started(Member), StartError) {
  let parent = self()
  new_with_initialiser(1000, initialise(_, slot, config, reports, parent))
  |> on_message(handle_message)
  |> actor.start
}

/// Sets the member up without waiting for the server: the first connect
/// is the member's first message.
fn initialise(
  subject: Subject(Message),
  slot: Int,
  config: MemberConfig,
  reports: Subject(MemberReport),
  parent: Pid,
) -> Result(Initialised(State, Message, Member), String) {
  trap_exits(True)
  let events = new_subject()
  let member = Member(subject:, pid: self())
  send(reports, MemberStarted(slot, member))
  send(subject, Connect(0, 0))
  let selector =
    new_selector()
    |> select(subject)
    |> select_map(events, EventReceived)
    |> select_trapped_exits(ExitReceived)
  State(slot:, config:, reports:, subject:, events:, parent:, connection: None)
  |> initialised
  |> selecting(selector)
  |> returning(member)
  |> Ok
}

// The process -----------------------------------------------------------------

fn handle_message(state: State, message: Message) -> Next(State, Message) {
  case message {
    Connect(attempt:, previous_wait_milliseconds:) ->
      continue(connect(state, attempt, previous_wait_milliseconds))
    Reset(connection:) -> continue(restore_connection(state, connection))
    CheckHealth(connection:) -> continue(validate_connection(state, connection))
    EventReceived(event:) -> relay_event(state, event)
    ExitReceived(exit:) -> exit_received(state, exit)
  }
}

/// Starts a connection process. A failed start is tried again after the
/// backoff of the connection settings.
fn connect(
  state: State,
  attempt: Int,
  previous_wait_milliseconds: Int,
) -> State {
  let settings =
    ConnectionConfig(
      ..state.config.connection,
      events: Some(to(state.events, identity)),
    )
  case connection.start(settings) {
    Ok(started) -> {
      report(state, MemberConnected(state.slot, started))
      State(..state, connection: Some(started))
    }
    Error(error) -> {
      report(state, MemberConnectFailed(state.slot, error))
      let wait =
        create_backoff_wait(
          state.config.connection.reconnect,
          attempt,
          previous_wait_milliseconds,
        )
      send_after(state.subject, wait, Connect(attempt + 1, wait))
      State(..state, connection: None)
    }
  }
}

/// A connection that is idle gets no query. One inside a transaction, or
/// one whose process is gone, gets a ROLLBACK. The status is the one after
/// every request that the connection has: a request of a caller that
/// stopped waiting still runs, and may begin a transaction.
fn restore_connection(state: State, held: Connection(String)) -> State {
  let deadline = Within(state.config.rollback_deadline_milliseconds)
  case get_settled_transaction_status(deadline, held) {
    Ok(Idle) -> ready(state)
    Ok(InTransaction)
    | Ok(InFailedTransaction)
    | Error(SettleFailed(..))
    | Error(SettleNotConnected(..)) -> run_rollback(state, held)
  }
}

fn run_rollback(state: State, held: Connection(String)) -> State {
  let deadline = Within(state.config.rollback_deadline_milliseconds)
  case run_transaction_rollback(deadline, held) {
    Ok(_outcomes) -> ready(state)
    // A failed check or rollback makes the session unsafe to reuse.
    Error(FixedStatementFailed(..))
    | Error(FixedStatementNotConnected(..))
    | Error(FixedStatementRefused(..))
    | Error(FixedStatementAnswerUnexpected) -> replace(state, held)
  }
}

fn validate_connection(state: State, idle: Connection(String)) -> State {
  let deadline = Within(state.config.health_check_deadline_milliseconds)
  case validate_connection_health(deadline, idle) {
    Ok(_outcomes) -> ready(state)
    // A failed check or rollback makes the session unsafe to reuse.
    Error(FixedStatementFailed(..))
    | Error(FixedStatementNotConnected(..))
    | Error(FixedStatementRefused(..))
    | Error(FixedStatementAnswerUnexpected) -> replace(state, idle)
  }
}

fn ready(state: State) -> State {
  report(state, MemberReady(state.slot))
  state
}

/// Stops the connection and starts a new one. Each process speaks only for
/// itself: the subscriber of the connection's events hears the events of
/// the stopped process, then the `Connected` of the new one, and the
/// pool hears `MemberReplacing`.
fn replace(state: State, broken: Connection(String)) -> State {
  connection.stop(broken)
  let state = omit_stale_events(state)
  report(state, MemberReplacing(state.slot))
  connect(state, 0, 0)
}

/// Takes the events that the stopped connection sent before it stopped out
/// of the mailbox, so that none of them is taken for an event of the next
/// connection. The stop waits for the process's answer, and the process
/// sent each of its events before that answer, so they are all here. The
/// subscriber still gets each of them.
fn omit_stale_events(state: State) -> State {
  case receive(state.events, 0) {
    Ok(event) -> tell(state, event) |> omit_stale_events
    Error(Nil) -> state
  }
}

/// The report of a connection event. The member reports a new connection
/// itself, as `MemberConnected`, once its start worked, and a member's
/// connection starts with `start`, which never sends `ConnectFailed`.
fn get_report_of_event(
  slot: Int,
  event: ConnectionEvent(String),
) -> Option(MemberReport) {
  case event {
    Disconnected(error:) -> Some(SessionLost(slot, error))
    ReconnectFailed(error:) -> Some(MemberConnectFailed(slot, error))
    Reconnected -> Some(SessionBack(slot))
    Connected | ConnectFailed(_error) -> None
  }
}

/// The exit of the supervisor stops the connection with a Terminate, then
/// the member. Any other exit that is not normal is the one of the
/// connection process, the only other process that the member links to.
fn exit_received(state: State, exit: ExitMessage) -> Next(State, Message) {
  let ExitMessage(pid:, reason:) = exit
  handle_member_exit(pid, state, reason)
}

fn report(state: State, member_report: MemberReport) -> Nil {
  send(state.reports, member_report)
}

/// Sends the event of the connection through the events sink of the
/// connection settings, if they have one.
fn tell(state: State, event: ConnectionEvent(String)) -> State {
  case state.config.connection.events {
    Some(events) -> deliver(events, event) |> add_events(state, _)
    None -> state
  }
}

/// An events sink whose map crashed is dropped: the member sends nothing
/// to it again.
fn add_events(state: State, delivery: Delivery) -> State {
  case delivery {
    Delivered -> state
    MapFailed -> {
      let connection = ConnectionConfig(..state.config.connection, events: None)
      State(..state, config: MemberConfig(..state.config, connection:))
    }
  }
}

fn relay_event(state: State, event: ConnectionEvent(String)) {
  map(get_report_of_event(state.slot, event), report(state, _))
  continue(tell(state, event))
}

fn stop_member(state: State) {
  map(state.connection, connection.stop)
  stop()
}

fn replace_member(state: State) {
  let state = omit_stale_events(state)
  report(state, MemberReplacing(state.slot))
  continue(connect(state, 0, 0))
}

fn handle_member_exit(pid: Pid, state: State, reason: ExitReason) {
  case pid == state.parent, reason {
    True, _ -> stop_member(state)
    False, Normal -> continue(state)
    False, _crashed -> replace_member(state)
  }
}
