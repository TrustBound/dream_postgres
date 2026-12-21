//// Startup and login: connecting the socket, and the messages of the login.

import dream_postgres/internal/driver/connection/event.{
  type ConnectError, LoginRefused, LoginRequiresTls, LoginSendFailed,
  LoginSocketFailed, LoginUndecodable, SetupTimedOut, TransportRefused,
}
import dream_postgres/internal/driver/connection/settings.{type ConnectionConfig}
import dream_postgres/internal/driver/deadline.{
  type Deadline, create_deadline, get_time_left, has_passed,
}
import dream_postgres/internal/driver/decode.{deserialize_backend}
import dream_postgres/internal/driver/login.{
  type LoginMessage, type LoginOutcome, type LoginStartError, type LoginState,
  type LoginStep, ChannelBindingRequiresTls, Continue, LoggedIn,
  get_session_text, random_client_nonce, serialize_login_message, start,
}
import dream_postgres/internal/driver/message.{Decoded, NeedMoreBytes}
import dream_postgres/internal/driver/transport.{
  type Connection, type ReceiveError, type TransportError, ConnectTimedOut,
  ReceiveFailed, ReceiveTimedOut, close, connect, get_server_certificate,
  load_next_message, receive, send,
}
import gleam/option.{None, Some}
import gleam/result.{map_error, replace, try}

/// A connection after the login: the socket, the bytes after the login's
/// ReadyForQuery, and what the login gave.
pub type Session(text) {
  Session(socket: Connection, bytes: BitArray, outcome: LoginOutcome(text))
}

/// Connects and logs in, with the socket in passive mode. After it, the
/// socket sends its next message to this process.
pub fn start_session(
  config: ConnectionConfig(text),
) -> Result(Session(text), ConnectError(text)) {
  let setup_deadline = create_deadline(config.setup_timeout_milliseconds)
  use socket <- try(
    connect(config.transport, setup_deadline)
    |> map_error(setup_transport_error(_, setup_deadline)),
  )
  case authenticate_session(config, setup_deadline, socket) {
    Ok(session) -> Ok(session)
    Error(error) -> {
      close(socket)
      Error(error)
    }
  }
}

/// A step that timed out once the setup deadline had passed ran out of the
/// setup time. Any other failure is the transport's own, for example the
/// connect timeout of one TCP connect while setup time was left.
fn setup_transport_error(
  error: TransportError,
  setup_deadline: Deadline,
) -> ConnectError(text) {
  case error, has_passed(setup_deadline) {
    ConnectTimedOut, True -> SetupTimedOut
    _, _ -> TransportRefused(error)
  }
}

fn authenticate_session(
  config: ConnectionConfig(text),
  setup_deadline: Deadline,
  socket: Connection,
) -> Result(Session(text), ConnectError(text)) {
  use #(state, first) <- try(
    start(config.login, random_client_nonce(), get_server_certificate(socket))
    |> map_error(login_start_error),
  )
  use Nil <- try(run_login_write(first, socket))
  use session <- try(get_login_messages(state, <<>>, setup_deadline, socket))
  load_next_message(socket)
  |> map_error(LoginSocketFailed)
  |> replace(session)
}

fn login_start_error(error: LoginStartError) -> ConnectError(text) {
  case error {
    ChannelBindingRequiresTls -> LoginRequiresTls
  }
}

fn get_login_messages(
  state: LoginState(text),
  bytes: BitArray,
  setup_deadline: Deadline,
  socket: Connection,
) -> Result(Session(text), ConnectError(text)) {
  case deserialize_backend(bytes, get_session_text(state)) {
    Ok(Decoded(message, rest)) ->
      login.step(state, message)
      |> map_error(LoginRefused)
      |> try(get_login_step(_, rest, setup_deadline, socket))
    Ok(NeedMoreBytes) ->
      serialize_more_login_bytes(state, bytes, setup_deadline, socket)
    Error(error) -> Error(LoginUndecodable(error))
  }
}

fn get_login_step(
  step: LoginStep(text),
  rest: BitArray,
  setup_deadline: Deadline,
  socket: Connection,
) -> Result(Session(text), ConnectError(text)) {
  case step {
    LoggedIn(outcome) -> Ok(Session(socket:, bytes: rest, outcome:))
    Continue(state:, reply: Some(message)) ->
      send_login_message(message, state, rest, setup_deadline, socket)
    Continue(state:, reply: None) ->
      get_login_messages(state, rest, setup_deadline, socket)
  }
}

fn serialize_more_login_bytes(
  state: LoginState(text),
  bytes: BitArray,
  setup_deadline: Deadline,
  socket: Connection,
) -> Result(Session(text), ConnectError(text)) {
  use more <- try(
    receive(get_time_left(setup_deadline), socket)
    |> map_error(login_receive_error),
  )
  get_login_messages(state, <<bytes:bits, more:bits>>, setup_deadline, socket)
}

/// A login message cannot fail to encode: the login checks each value
/// that it holds (see `login.encode_login_message`).
fn run_login_write(
  message: LoginMessage(text),
  socket: Connection,
) -> Result(Nil, ConnectError(text)) {
  send(serialize_login_message(message), socket)
  |> map_error(LoginSendFailed)
}

/// The receive waits for the time left of the setup, so its timeout is
/// the end of the setup.
fn login_receive_error(error: ReceiveError) -> ConnectError(text) {
  case error {
    ReceiveTimedOut -> SetupTimedOut
    ReceiveFailed(error) -> LoginSocketFailed(error)
  }
}

fn send_login_message(
  message: LoginMessage(text),
  state: LoginState(text),
  rest: BitArray,
  setup_deadline: Deadline,
  socket: Connection,
) {
  use Nil <- try(run_login_write(message, socket))
  get_login_messages(state, rest, setup_deadline, socket)
}
