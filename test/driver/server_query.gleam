//// A test helper that runs the query steps on a logged-in connection to a
//// driver server, the way the connection process will: it sends the
//// step's messages, decodes each message of the server, gives it to the
//// step function, and sends what the step asks, until the step is done.

import dream_postgres/internal/driver/decode.{deserialize_backend}
import dream_postgres/internal/driver/encode.{encode}
import dream_postgres/internal/driver/login/login_config.{PreferChannelBinding}
import dream_postgres/internal/driver/message.{
  type BackendMessage, type EncodeError, type FrontendMessage,
  type ProtocolError, type ServerReport, Decoded, NeedMoreBytes, Protocol30,
}
import dream_postgres/internal/driver/query/step.{
  type Start, type Step, type UnexpectedMessage, ConnectionEnded, Finished, Send,
  Wait,
}
import dream_postgres/internal/driver/session_text.{utf8_text}
import dream_postgres/internal/driver/transport.{
  type Connection, type ReceiveError, type SendError, NoTls, receive, send,
}
import driver/server_login.{type LoginFailure, TestLogin, open_logged_in}
import driver/servers.{type Server}
import gleam/bit_array.{concat}
import gleam/list.{try_map}
import gleam/result.{map, map_error, try}

/// Why a test query failed, at the layer where it failed.
pub type QueryFailure {
  LoginFailed(failure: LoginFailure)
  SendRefused(error: SendError)
  ReceiveRefused(error: ReceiveError)
  EncodeFailed(error: EncodeError)
  DecodeFailed(error: ProtocolError)
  StepRefused(error: UnexpectedMessage(String))
  ServerEnded(report: ServerReport(String))
}

/// A logged-in connection, and the bytes that came but are not read yet.
pub type Session {
  Session(connection: Connection, bytes: BitArray)
}

/// A step function of a module of `dream_postgres/internal/driver/query`.
pub type StepFunction(state, outcome) =
  fn(state, BackendMessage(String)) ->
    Result(Step(state, outcome, String), UnexpectedMessage(String))

/// Logs in as `dream` with SCRAM over plain TCP, and gives the session.
/// The connection closes when the test process ends.
pub fn open_session(server: Server) -> Result(Session, QueryFailure) {
  let test_login =
    TestLogin(
      host: "localhost",
      tls: NoTls,
      user: "dream",
      password: "dream",
      channel_binding: PreferChannelBinding,
      protocol_version: Protocol30,
    )
  open_logged_in(test_login, server)
  |> map(session_of)
  |> map_error(LoginFailed)
}

/// Runs one query step to its end, and gives its outcome and the session
/// after it.
pub fn run_step(
  session: Session,
  start: Start(state, String),
  step: StepFunction(state, outcome),
) -> Result(#(outcome, Session), QueryFailure) {
  use Nil <- try(send_messages(start.messages, session.connection))
  read_messages(session, start.state, step)
}

fn session_of(opened: #(Connection, BitArray)) -> Session {
  Session(connection: opened.0, bytes: opened.1)
}

fn read_messages(
  session: Session,
  state: state,
  step: StepFunction(state, outcome),
) -> Result(#(outcome, Session), QueryFailure) {
  case deserialize_backend(session.bytes, utf8_text()) {
    Ok(Decoded(message, rest)) ->
      step(state, message)
      |> map_error(StepRefused)
      |> try(next_step(Session(..session, bytes: rest), _, step))
    Ok(NeedMoreBytes) -> read_more(session, state, step)
    Error(error) -> Error(DecodeFailed(error))
  }
}

fn next_step(
  session: Session,
  query_step: Step(state, outcome, String),
  step: StepFunction(state, outcome),
) -> Result(#(outcome, Session), QueryFailure) {
  case query_step {
    Finished(outcome) -> Ok(#(outcome, session))
    Wait(state) -> read_messages(session, state, step)
    Send(bytes, state) -> send_and_read(session, bytes, state, step)
    ConnectionEnded(report, _messages) -> Error(ServerEnded(report))
  }
}

fn send_and_read(
  session: Session,
  bytes: BitArray,
  state: state,
  step: StepFunction(state, outcome),
) -> Result(#(outcome, Session), QueryFailure) {
  use Nil <- try(send(bytes, session.connection) |> map_error(SendRefused))
  read_messages(session, state, step)
}

fn read_more(
  session: Session,
  state: state,
  step: StepFunction(state, outcome),
) -> Result(#(outcome, Session), QueryFailure) {
  use more <- try(
    receive(5000, session.connection) |> map_error(ReceiveRefused),
  )
  read_messages(
    Session(..session, bytes: <<session.bytes:bits, more:bits>>),
    state,
    step,
  )
}

fn send_messages(
  messages: List(FrontendMessage(String)),
  connection: Connection,
) -> Result(Nil, QueryFailure) {
  use bytes <- try(try_each_encoded(messages) |> map_error(EncodeFailed))
  send(bytes, connection) |> map_error(SendRefused)
}

fn try_each_encoded(
  messages: List(FrontendMessage(String)),
) -> Result(BitArray, EncodeError) {
  messages
  |> try_map(encode(_, utf8_text()))
  |> map(concat)
}
