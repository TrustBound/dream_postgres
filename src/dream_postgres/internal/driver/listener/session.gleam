//// The session of a listener: the actor that owns the connection process,
//// runs each `LISTEN` and `UNLISTEN` that the registry asks for, and reports
//// each notification and change of the connection to the registry (see
//// `driver/listener`).
////
//// This module is internal to Dream Postgres.

import dream_postgres/internal/driver/connection.{supervised}
import dream_postgres/internal/driver/connection/call.{type Connection}
import dream_postgres/internal/driver/connection/event.{
  type ConnectionEvent, ConnectFailed, Connected, Disconnected, ReconnectFailed,
  Reconnected,
}
import dream_postgres/internal/driver/connection/outcome.{type Notification}
import dream_postgres/internal/driver/connection/request_failure.{
  type SimpleQueryError, ConnectionEnded, ConnectionProcessDown, DeadlinePassed,
  SimpleQueryCopyRefused, SimpleQueryFailed, SimpleQueryNotConnected,
  SimpleQueryRefused, SimpleQueryRequestFailed, SimpleQueryUnencodable,
}
import dream_postgres/internal/driver/connection/settings.{ConnectionConfig}
import dream_postgres/internal/driver/connection/simple_query.{
  run_listener_simple_query,
}
import dream_postgres/internal/driver/deadline.{type RequestDeadline}
import dream_postgres/internal/driver/listener/process_message.{
  type Listened, type ListenerConfig, type ReplyTo, type SessionMessage,
  ChannelHasZeroByte, CloseRequest, ConnectionChanged, ConnectionNotified,
  ListenAnswerUnexpected, ListenDeadlinePassed, ListenLost, ListenNotDone,
  ListenRefused, ListenRequest, ListenWorked, ListenerConnectionDown,
  NotificationReceived, SessionConnectFailed, SessionLost, SessionStarted,
  SessionUp, UnlistenRequest, reply, send_to_registry,
}
import dream_postgres/internal/driver/sink.{to}
import gleam/erlang/process.{
  type Pid, type Subject, new_selector, new_subject, select, select_map, self,
}
import gleam/function.{identity}
import gleam/option.{None, Some}
import gleam/otp/actor.{
  type Initialised, type Next, type StartError, type Started, continue,
  initialised, new_with_initialiser, on_message, returning, selecting,
}
import gleam/result.{replace, replace_error}
import gleam/string.{replace as replace_text}

type SessionState {
  SessionState(
    connection: Connection(String),
    /// The process ID of the registry, looked up once when the session
    /// started.
    registry: Pid,
    deadline: RequestDeadline,
  )
}

/// The start of the session does no I/O: its connection process starts
/// supervised, and connects after it.
pub fn start(
  config: ListenerConfig,
  registry: Pid,
) -> Result(Started(Subject(SessionMessage)), StartError) {
  let timeout = config.connection.setup_timeout_milliseconds
  new_with_initialiser(timeout, init_session(_, config, registry))
  |> on_message(handle_session_message)
  |> actor.start
}

fn init_session(
  subject: Subject(SessionMessage),
  config: ListenerConfig,
  registry: Pid,
) -> Result(
  Initialised(SessionState, SessionMessage, Subject(SessionMessage)),
  String,
) {
  let notifications = new_subject()
  let events = new_subject()
  let connection_config =
    ConnectionConfig(
      ..config.connection,
      events: Some(to(events, identity)),
      notifications: Some(to(notifications, identity)),
      notices: None,
    )
  supervised(connection_config).start()
  |> result.map(session_initialised(
    subject,
    config,
    registry,
    _,
    notifications,
    events,
  ))
  |> replace_error("the connection process did not start")
}

/// Tells the registry that the session started, before any event of its
/// connection, so the registry knows the session before its first report.
fn session_initialised(
  subject: Subject(SessionMessage),
  config: ListenerConfig,
  registry: Pid,
  started: Started(Connection(String)),
  notifications: Subject(Notification(String)),
  events: Subject(ConnectionEvent(String)),
) -> Initialised(SessionState, SessionMessage, Subject(SessionMessage)) {
  send_to_registry(registry, SessionStarted(subject, self()))
  let state =
    SessionState(connection: started.data, registry:, deadline: config.deadline)
  let selector =
    new_selector()
    |> select(subject)
    |> select_map(notifications, ConnectionNotified)
    |> select_map(events, ConnectionChanged)
  initialised(state)
  |> selecting(selector)
  |> returning(subject)
}

fn handle_session_message(
  state: SessionState,
  message: SessionMessage,
) -> Next(SessionState, SessionMessage) {
  case message {
    ListenRequest(channel:, reply: reply_to) ->
      handle_listen(reply_to, state, channel)
    UnlistenRequest(channel:, reply: reply_to) ->
      handle_unlisten(state, channel, reply_to)
    CloseRequest(reply: reply_to) -> stop_session(state, reply_to)
    ConnectionNotified(notification) -> handle_notification(state, notification)
    ConnectionChanged(event) -> handle_event(state, event)
  }
}

/// Tells the registry what changed. A failed reconnect needs nothing: the
/// connection process tries again by itself, and the registry told each
/// subscriber at the loss.
fn report(state: SessionState, event: ConnectionEvent(String)) -> Nil {
  case event {
    Connected | Reconnected -> send_to_registry(state.registry, SessionUp)
    ConnectFailed(error) ->
      send_to_registry(state.registry, SessionConnectFailed(error))
    ReconnectFailed(_error) -> Nil
    Disconnected(_error) -> send_to_registry(state.registry, SessionLost)
  }
}

/// Sends `UNLISTEN`. Its result changes nothing (see `unlisten`).
fn run_unlisten(state: SessionState, channel: String) -> Nil {
  case run(state, "UNLISTEN " <> quoted(channel)) {
    // The registry has already removed the subscriber. Lost sessions
    // reconnect with the remaining channels. A refused UNLISTEN can
    // only produce messages the registry no longer delivers.
    Ok(Nil)
    | Error(SimpleQueryRequestFailed(..))
    | Error(SimpleQueryNotConnected(..))
    | Error(SimpleQueryUnencodable(..))
    | Error(SimpleQueryRefused(..))
    | Error(SimpleQueryFailed(..))
    | Error(SimpleQueryCopyRefused(..)) -> Nil
  }
}

fn run_listen(state: SessionState, channel: String) -> Listened {
  run(state, "LISTEN " <> quoted(channel)) |> listened
}

/// The SQL is one `LISTEN` in one Query message. Its only encode failure
/// is the zero byte: the message is far below the 2 GiB limit, because
/// the channel has at most 63 bytes. A PostgreSQL server answers it with
/// one result or one error, so `SimpleQueryFailed` and `SimpleQueryCopyRefused` come
/// only from a server that breaks the protocol.
fn listened(result: Result(Nil, SimpleQueryError(String))) -> Listened {
  case result {
    Ok(Nil) -> ListenWorked
    Error(SimpleQueryRequestFailed(ConnectionEnded(_)))
    | Error(SimpleQueryNotConnected(_)) -> ListenLost
    Error(SimpleQueryRequestFailed(ConnectionProcessDown)) ->
      ListenNotDone(ListenerConnectionDown)
    Error(SimpleQueryRequestFailed(DeadlinePassed(cancelled:))) ->
      ListenNotDone(ListenDeadlinePassed(cancelled))
    Error(SimpleQueryUnencodable(_zero_byte)) ->
      ListenNotDone(ChannelHasZeroByte)
    Error(SimpleQueryRefused(report:, transaction_status:)) ->
      ListenNotDone(ListenRefused(report, transaction_status))
    Error(SimpleQueryFailed(..)) | Error(SimpleQueryCopyRefused(..)) ->
      ListenNotDone(ListenAnswerUnexpected)
  }
}

fn run(
  state: SessionState,
  sql: String,
) -> Result(Nil, SimpleQueryError(String)) {
  run_listener_simple_query(sql, state.deadline, state.connection)
  |> replace(Nil)
}

/// The channel as a quoted identifier, so its name stays exact.
fn quoted(channel: String) -> String {
  "\"" <> replace_text(channel, "\"", "\"\"") <> "\""
}

fn handle_listen(
  reply_to: ReplyTo(Listened),
  state: SessionState,
  channel: String,
) {
  reply(reply_to, run_listen(state, channel))
  continue(state)
}

fn handle_unlisten(
  state: SessionState,
  channel: String,
  reply_to: ReplyTo(Nil),
) {
  run_unlisten(state, channel)
  reply(reply_to, Nil)
  continue(state)
}

fn stop_session(state: SessionState, reply_to: ReplyTo(Nil)) {
  connection.stop(state.connection)
  reply(reply_to, Nil)
  actor.stop()
}

fn handle_notification(
  state: SessionState,
  notification: Notification(String),
) {
  send_to_registry(state.registry, NotificationReceived(notification))
  continue(state)
}

fn handle_event(state: SessionState, event: ConnectionEvent(String)) {
  report(state, event)
  continue(state)
}
