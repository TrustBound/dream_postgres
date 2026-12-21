//// A test helper that logs in to a driver server with the transport and
//// the login steps, the way the connection process will. It reads the
//// server's bytes, decodes each message, gives it to `login.step`, and
//// sends each reply, until the login is done or fails.

import dream_postgres/internal/driver/decode.{deserialize_backend}
import dream_postgres/internal/driver/login.{
  type ClientNonce, type ClientNonceError, type LoginError, type LoginMessage,
  type LoginOutcome, type LoginStartError, type LoginState, type LoginStep,
  Continue, LoggedIn, get_client_nonce, random_client_nonce,
  serialize_login_message, start, step,
}
import dream_postgres/internal/driver/login/login_config.{
  type ChannelBindingSetting, type ConfigError,
}
import dream_postgres/internal/driver/message.{
  type ProtocolError, type ProtocolVersion, Decoded, NeedMoreBytes,
}
import dream_postgres/internal/driver/session_text.{utf8_text}
import dream_postgres/internal/driver/transport.{
  type Connection, type ReceiveError, type SendError, type Tls,
  type TransportError, TransportConfig, address, close, get_server_certificate,
  receive, send,
}
import driver/servers.{type Server, database}
import fixtures/transport_connect.{connect_with_minute_deadline}
import gleam/option.{type Option, None, Some}
import gleam/pair
import gleam/result.{map, map_error, replace_error, try}

/// Why a test login failed, at the layer where it failed.
pub type LoginFailure {
  AddressRefused
  ConfigRefused(error: ConfigError)
  TransportFailed(error: TransportError)
  SendRefused(error: SendError)
  ReceiveRefused(error: ReceiveError)
  DecodeFailed(error: ProtocolError)
  NonceRefused(error: ClientNonceError)
  StartFailed(error: LoginStartError)
  LoginFailed(error: LoginError(String))
}

/// One test login.
pub type TestLogin {
  TestLogin(
    host: String,
    tls: Tls,
    user: String,
    password: String,
    channel_binding: ChannelBindingSetting,
    protocol_version: ProtocolVersion,
  )
}

/// Logs in to the server, then closes the connection.
pub fn log_in(
  test_login: TestLogin,
  server: Server,
) -> Result(LoginOutcome(String), LoginFailure) {
  log_in_with(test_login, random_client_nonce(), server)
}

/// Logs in with the given client nonce bytes, then closes the connection.
/// Fails with `NonceRefused` when `login.client_nonce` refuses the bytes.
pub fn log_in_with_nonce(
  test_login: TestLogin,
  nonce_bytes: BitArray,
  server: Server,
) -> Result(LoginOutcome(String), LoginFailure) {
  use nonce <- try(get_client_nonce(nonce_bytes) |> map_error(NonceRefused))
  log_in_with(test_login, nonce, server)
}

/// Logs in and keeps the connection open. The caller closes it.
///
/// The result is the connection and the bytes that came after the
/// ReadyForQuery of the login.
pub fn open_logged_in(
  test_login: TestLogin,
  server: Server,
) -> Result(#(Connection, BitArray), LoginFailure) {
  use config <- try(login_config(test_login))
  use connection <- try(open(test_login, server))
  case run_login(config, random_client_nonce(), connection) {
    Ok(#(_outcome, rest)) -> Ok(#(connection, rest))
    Error(failure) -> close_with(failure, connection)
  }
}

fn log_in_with(
  test_login: TestLogin,
  nonce: ClientNonce,
  server: Server,
) -> Result(LoginOutcome(String), LoginFailure) {
  use config <- try(login_config(test_login))
  use connection <- try(open(test_login, server))
  let outcome = run_login(config, nonce, connection)
  close(connection)
  outcome |> map(pair.first)
}

fn close_with(
  failure: LoginFailure,
  connection: Connection,
) -> Result(a, LoginFailure) {
  close(connection)
  Error(failure)
}

fn login_config(
  test_login: TestLogin,
) -> Result(login_config.LoginConfig(String), LoginFailure) {
  login_config.new(
    user: test_login.user,
    database: database,
    password: login_config.password(test_login.password),
    parameters: [],
    channel_binding: test_login.channel_binding,
    protocol_version: test_login.protocol_version,
    text: utf8_text(),
  )
  |> map_error(ConfigRefused)
}

fn open(
  test_login: TestLogin,
  server: Server,
) -> Result(Connection, LoginFailure) {
  use checked <- try(
    address(test_login.host, server.port)
    |> replace_error(AddressRefused),
  )
  connect_with_minute_deadline(TransportConfig(
    checked,
    test_login.tls,
    5000,
    5000,
  ))
  |> map_error(TransportFailed)
}

fn run_login(
  config: login_config.LoginConfig(String),
  nonce: ClientNonce,
  connection: Connection,
) -> Result(#(LoginOutcome(String), BitArray), LoginFailure) {
  use #(state, first) <- try(
    start(config, nonce, get_server_certificate(connection))
    |> map_error(StartFailed),
  )
  use Nil <- try(send_message(first, connection))
  read_messages(state, <<>>, connection)
}

fn read_messages(
  state: LoginState(String),
  bytes: BitArray,
  connection: Connection,
) -> Result(#(LoginOutcome(String), BitArray), LoginFailure) {
  case deserialize_backend(bytes, utf8_text()) {
    Ok(Decoded(message, rest)) ->
      step(state, message)
      |> map_error(LoginFailed)
      |> try(next_step(_, rest, connection))
    Ok(NeedMoreBytes) -> read_more(state, bytes, connection)
    Error(error) -> Error(DecodeFailed(error))
  }
}

fn next_step(
  login_step: LoginStep(String),
  rest: BitArray,
  connection: Connection,
) -> Result(#(LoginOutcome(String), BitArray), LoginFailure) {
  case login_step {
    LoggedIn(outcome) -> Ok(#(outcome, rest))
    Continue(state:, reply:) -> reply_and_read(state, reply, rest, connection)
  }
}

fn reply_and_read(
  state: LoginState(String),
  reply: Option(LoginMessage(String)),
  rest: BitArray,
  connection: Connection,
) -> Result(#(LoginOutcome(String), BitArray), LoginFailure) {
  use Nil <- try(send_reply(reply, connection))
  read_messages(state, rest, connection)
}

fn send_reply(
  reply: Option(LoginMessage(String)),
  connection: Connection,
) -> Result(Nil, LoginFailure) {
  case reply {
    Some(message) -> send_message(message, connection)
    None -> Ok(Nil)
  }
}

fn read_more(
  state: LoginState(String),
  bytes: BitArray,
  connection: Connection,
) -> Result(#(LoginOutcome(String), BitArray), LoginFailure) {
  use more <- try(receive(5000, connection) |> map_error(ReceiveRefused))
  read_messages(state, <<bytes:bits, more:bits>>, connection)
}

fn send_message(
  message: LoginMessage(String),
  connection: Connection,
) -> Result(Nil, LoginFailure) {
  send(serialize_login_message(message), connection) |> map_error(SendRefused)
}
