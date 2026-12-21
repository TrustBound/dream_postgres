//// The login of a PostgreSQL connection, as a state machine of pure
//// functions: from the StartupMessage to the first ReadyForQuery.
////
//// The caller owns the socket. `driver/login/login_config.new` checks the
//// login settings before any connection is made. After the connection (and its TLS, if any) is up,
//// `start` gives the StartupMessage, with a client nonce from
//// `random_client_nonce`. Then the caller gives each message of
//// the server to `step`, and sends the reply that `step` gives, until
//// `step` gives `LoggedIn` or an error. `encode_login_message` gives the
//// bytes of each message to send. It cannot fail: each value that a login
//// message holds has a limit that keeps the message within its length
//// field, and the login checks it before it makes the message.
////
//// The login methods are: no password, a cleartext password, MD5, and
//// SCRAM-SHA-256 (with SCRAM-SHA-256-PLUS over TLS). Kerberos V5, GSSAPI and
//// SSPI are errors that name the method.
////
//// No value of this module holds the password as a string (see
//// `driver/login/login_config`).
////
//// This module is internal to Dream Postgres.

import dream_postgres/internal/driver/channel_binding.{
  type CertificateError, create_server_end_point_hash,
}
import dream_postgres/internal/driver/crypto.{Md5, create_random_bytes, hash}
import dream_postgres/internal/driver/login/login_config.{
  type ChannelBindingSetting, type LoginConfig, type Password,
  DisableChannelBinding, PreferChannelBinding, RequireChannelBinding,
  create_login_password, format_password_text, get_channel_binding,
  longest_password, parameters, protocol_version, session_text, user,
  validate_password_text,
}
import dream_postgres/internal/driver/message.{
  type BackendEvent, type BackendMessage, type ProtocolVersion,
  type ServerReport, type TransactionStatus, AuthenticationCleartextPassword,
  AuthenticationGss, AuthenticationKerberosV5, AuthenticationMd5Password,
  AuthenticationOk, AuthenticationSasl, AuthenticationSaslContinue,
  AuthenticationSaslFinal, AuthenticationSspi, BackendKeyData, ErrorResponse,
  NegotiateProtocolVersion, NoticeResponse, ParameterStatus, Protocol30,
  Protocol32, ReadyForQuery, Reply,
}
import dream_postgres/internal/driver/scram.{
  type ChannelBinding, type ClientFinal, type ClientFirst, type ServerFinalError,
  type ServerFirstError, ClientWithoutChannelBinding, ServerEndPoint,
  ServerWithoutChannelBinding, client_first, format_client_final_message,
  format_client_first_message, get_bare_message_before_nonce, get_base64_length,
  get_client_final, get_longest_base64_input, length_field_bytes,
  longest_sasl_message, longest_server_nonce, server_end_point_header,
  validate_server_final,
}
import dream_postgres/internal/driver/session_text.{type SessionText}
import gleam/bit_array.{base16_encode, byte_size, concat}
import gleam/bool.{guard}
import gleam/dict.{type Dict, insert, new}
import gleam/int.{min}
import gleam/list.{contains, map as map_list, reverse}
import gleam/option.{type Option, None, Some}
import gleam/result.{map, map_error, replace_error, try}
import gleam/string.{lowercase}

/// The fewest random bytes of a SCRAM client nonce. libpq uses 18
/// (`SCRAM_RAW_NONCE_LEN`).
pub const shortest_client_nonce = 18

/// The user name of the client-first-message. PostgreSQL ignores it and
/// uses the user of the StartupMessage, so the login sends the empty name,
/// as libpq does.
const scram_user_name = ""

/// The zero byte after the mechanism name of a SASLInitialResponse.
const mechanism_end_bytes = 1

/// The Int32 length of the client-first-message in a SASLInitialResponse.
const client_first_length_bytes = 4

/// The random bytes that a PostgreSQL server adds to the client nonce to
/// make the server nonce: `SCRAM_RAW_NONCE_LEN`, 18
/// (`src/include/common/scram-common.h`, used in
/// `src/backend/libpq/auth-scram.c`).
const postgres_server_nonce_bytes = 18

const scram_mechanism = "SCRAM-SHA-256"

const scram_plus_mechanism = "SCRAM-SHA-256-PLUS"

/// A login method of the server.
pub type LoginMethod {
  /// The server lets the user in with no password.
  TrustLogin
  /// A cleartext password.
  CleartextLogin
  /// An MD5 hash of the password.
  Md5Login
  /// A SCRAM mechanism: `SCRAM-SHA-256` or `SCRAM-SHA-256-PLUS`.
  ScramLogin(mechanism: String)
  /// SASL, with the mechanisms that the server offers.
  SaslLogin(mechanisms: List(String))
  /// Kerberos V5.
  KerberosV5Login
  /// GSSAPI.
  GssLogin
  /// SSPI.
  SspiLogin
}

/// The random bytes of a SCRAM client nonce: from `shortest_client_nonce`
/// to `longest_client_nonce()`. Only `client_nonce` and `random_client_nonce`
/// make one.
pub opaque type ClientNonce {
  ClientNonce(bytes: BitArray)
}

/// Why `client_nonce` refuses the bytes.
pub type ClientNonceError {
  /// The bytes are fewer than `shortest_client_nonce`.
  ClientNonceTooShort(length: Int)
  /// The bytes are more than `longest_client_nonce()`.
  ClientNonceTooLong(length: Int)
}

/// Why `start` refuses a login.
pub type LoginStartError {
  /// The setting is `RequireChannelBinding`, and the connection has no
  /// TLS.
  ChannelBindingRequiresTls
}

/// Why `step` ends a login.
pub type LoginError(text) {
  /// The server sent an ErrorResponse, for example `28P01` for a wrong
  /// password, with every field that it sent.
  ServerRejectedLogin(report: ServerReport(text))
  /// A message that the login does not expect at this step.
  UnexpectedMessage(message: BackendMessage(text))
  /// The server asks for a login method that the driver does not support.
  UnsupportedLoginMethod(method: LoginMethod)
  /// The server asks for a password, and the settings have none, or an
  /// empty one.
  PasswordRequired(method: LoginMethod)
  /// The password function gave a password with a zero byte, which would
  /// end it early. No password went to the server.
  PasswordHasZeroByte
  /// The server asks for a cleartext password, and the password has
  /// `length` bytes, more than `longest_password`. No password went to the
  /// server.
  PasswordTooLong(length: Int)
  /// The setting is `RequireChannelBinding`, and the server asks for a
  /// login method that does not bind to the channel.
  ChannelBindingNotOffered(method: LoginMethod)
  /// The server offers SCRAM-SHA-256-PLUS on a connection with no TLS.
  /// libpq stops here too: something between the client and the server
  /// may have removed the TLS.
  ChannelBindingOfferedWithoutTls
  /// The server certificate gives no channel binding data.
  CertificateHashFailed(error: CertificateError)
  /// The server-first-message of SCRAM is not valid, for example a server
  /// nonce that does not extend the client's nonce.
  ScramServerFirstFailed(error: ServerFirstError)
  /// The server-final-message of SCRAM is not valid, or it holds an error
  /// or a wrong server signature.
  ScramServerFinalFailed(error: ServerFinalError)
  /// The server answers with a protocol version that the driver does not
  /// speak, or a newer one than the login asked.
  UnsupportedProtocolVersion(major_version: Int, minor_version: Int)
}

/// The process ID and the secret key that a CancelRequest needs.
pub type CancelKey {
  CancelKey(process_id: Int, secret_key: BitArray)
}

/// What the server told the client during a login that worked.
pub type LoginOutcome(text) {
  LoginOutcome(
    /// Each ParameterStatus, by name, for example `server_version`.
    parameters: Dict(String, text),
    /// The BackendKeyData, if the server sent one.
    cancel_key: Option(CancelKey),
    /// The protocol version of the connection: the one the login asked, or
    /// 3.0 when the server answered NegotiateProtocolVersion with 3.0.
    protocol_version: ProtocolVersion,
    /// The `_pq_.` startup parameters that the server did not know, from
    /// its NegotiateProtocolVersion.
    unrecognized_options: List(String),
    /// Each NoticeResponse, in the order the server sent them.
    notices: List(ServerReport(text)),
    /// The transaction status of the first ReadyForQuery.
    transaction_status: TransactionStatus,
  )
}

/// A message that the login sends to the server. Only `start` and `step`
/// make one, from values that fit the message, so `encode_login_message`
/// cannot fail.
pub opaque type LoginMessage(text) {
  /// The StartupMessage of the settings that `new` checked: no zero byte,
  /// no empty or repeated name, and a length that its length field holds.
  StartupMessage(config: LoginConfig(text))
  /// A cleartext password of `longest_password` bytes or fewer with no
  /// zero byte, or the 35 characters of an MD5 hash.
  PasswordMessage(password: String)
  /// One of the two SCRAM mechanism names, and the client-first-message of
  /// a client nonce of `longest_client_nonce()` bytes or fewer.
  SaslInitialResponse(mechanism: String, first: ClientFirst)
  /// The client-final-message of a server nonce of
  /// `scram.longest_server_nonce()` bytes or fewer.
  SaslResponse(final: ClientFinal)
}

/// The state of a login between two messages of the server.
pub opaque type LoginState(text) {
  LoginState(
    stage: Stage,
    config: LoginConfig(text),
    client_nonce: ClientNonce,
    server_certificate: Option(BitArray),
    progress: Progress(text),
  )
}

/// The result of one step of a login.
pub type LoginStep(text) {
  /// The login goes on: send the reply, if any, then give the next message
  /// of the server to `step`.
  Continue(state: LoginState(text), reply: Option(LoginMessage(text)))
  /// The login is done. The connection is ready for queries.
  LoggedIn(outcome: LoginOutcome(text))
}

/// The message that the login waits for.
type Stage {
  /// A NegotiateProtocolVersion or a login request.
  AwaitingLoginRequest
  /// The server-first-message of SCRAM.
  AwaitingServerFirst(mechanism: String, first: ClientFirst)
  /// The server-final-message of SCRAM.
  AwaitingServerFinal(final: ClientFinal)
  /// The AuthenticationOk after a password or SCRAM.
  AwaitingAuthenticationOk
  /// ParameterStatus and BackendKeyData, until ReadyForQuery.
  AwaitingReadyForQuery
}

/// What the server told the client so far.
type Progress(text) {
  Progress(
    negotiated: Bool,
    protocol_version: ProtocolVersion,
    unrecognized_options: List(String),
    parameters: Dict(String, text),
    cancel_key: Option(CancelKey),
    /// The newest notice first.
    notices: List(ServerReport(text)),
  )
}

/// The most random bytes of a SCRAM client nonce: 618. The message holds
/// the nonce as padded base64, 4 characters for each 3 bytes, so 618 bytes
/// are 824 characters.
///
/// libpq makes a nonce of 18 random bytes (`SCRAM_RAW_NONCE_LEN` in
/// PostgreSQL's `src/include/common/scram-common.h`, master e347dae2d4),
/// which base64 makes 24 characters. Npgsql makes 18 bytes too (`GetNonce`
/// in `NpgsqlConnector.Auth.cs`). RFC 5802 sets no length.
///
/// The limit comes from `scram.longest_sasl_message`, the 1024 bytes of
/// length field and body that a PostgreSQL server reads in each SASL
/// message. The nonce goes into two of them, and each must fit:
///
/// 1. The SASLInitialResponse: the type byte `p`, then the length field
///    and `SCRAM-SHA-256-PLUS`, a zero byte, the length of the
///    client-first-message, and the client-first-message
///    `p=tls-server-end-point,,n=,r=<nonce>`. The longest one, with
///    channel binding, leaves 1024 - 4 - 19 - 4 - 24 - 5 = 968 characters
///    for the nonce.
/// 2. The SASLResponse: its client-final-message holds the server nonce,
///    which is the client nonce and the server's part. That part comes
///    from the server, not from the driver: a PostgreSQL server adds the
///    base64 of `SCRAM_RAW_NONCE_LEN` (18, `src/include/common/scram-common.h`
///    line 37) random bytes, 24 characters (`src/backend/libpq/auth-scram.c`,
///    `build_server_first_message`, lines 1228-1236 on REL_16_STABLE and
///    1232-1240 on master). So this limit depends on the server: a server
///    that adds a longer part leaves less room for the client nonce. The client nonce
///    has the `scram.longest_server_nonce()` (848) characters less 24: 824
///    characters.
///
/// The smaller of the two is 824 characters, which are the base64 of 618
/// bytes. With a longer nonce, the server refuses the SASLResponse, so
/// `client_nonce` refuses the nonce before the login.
pub fn longest_client_nonce() -> Int {
  let initial_response_characters =
    longest_sasl_message
    - length_field_bytes
    - string.byte_size(scram_plus_mechanism)
    - mechanism_end_bytes
    - client_first_length_bytes
    - string.byte_size(server_end_point_header)
    - string.byte_size(get_bare_message_before_nonce(scram_user_name))
  let response_characters =
    longest_server_nonce() - get_base64_length(postgres_server_nonce_bytes)
  min(initial_response_characters, response_characters)
  |> get_longest_base64_input
}

// The state machine -----------------------------------------------------------

/// A client nonce of `shortest_client_nonce` random bytes from
/// `crypto:strong_rand_bytes/1`. Use a new one for each login.
///
/// ## Returns
///
/// The new client nonce.
pub fn random_client_nonce() -> ClientNonce {
  ClientNonce(create_random_bytes(shortest_client_nonce))
}

/// A client nonce of the given bytes, for a login that must be the same
/// each time, as a test of the SCRAM exchange is.
///
/// ## Parameters
///
/// - `bytes`: from `shortest_client_nonce` to `longest_client_nonce()`
///   random bytes
///
/// ## Returns
///
/// - `Ok(ClientNonce)`: the client nonce
/// - `Error(ClientNonceTooShort(length))`: the bytes are too few
/// - `Error(ClientNonceTooLong(length))`: the bytes are too many
pub fn get_client_nonce(
  bytes: BitArray,
) -> Result(ClientNonce, ClientNonceError) {
  let length = byte_size(bytes)
  use <- guard(length < shortest_client_nonce, {
    Error(ClientNonceTooShort(length))
  })
  use <- guard(length > longest_client_nonce(), {
    Error(ClientNonceTooLong(length))
  })
  Ok(ClientNonce(bytes))
}

/// Starts a login on a connection that is up.
///
/// ## Parameters
///
/// - `config`: the checked settings
/// - `client_nonce`: a new one for each login, from `random_client_nonce`.
///   Only SCRAM uses it.
/// - `server_certificate`: the DER bytes of the server's TLS certificate,
///   or `None` for a connection with no TLS
///
/// ## Returns
///
/// - `Ok(#(LoginState, LoginMessage))`: the state, and the StartupMessage
///   to send
/// - `Error(ChannelBindingRequiresTls)`: the settings require channel
///   binding, and the connection has no TLS
pub fn start(
  config: LoginConfig(text),
  client_nonce: ClientNonce,
  server_certificate: Option(BitArray),
) -> Result(#(LoginState(text), LoginMessage(text)), LoginStartError) {
  let requires_tls = get_channel_binding(config) == RequireChannelBinding
  use <- guard(requires_tls && server_certificate == None, {
    Error(ChannelBindingRequiresTls)
  })
  let state = initial_state(config, client_nonce, server_certificate)
  Ok(#(state, StartupMessage(config)))
}

/// How the session of the login reads and writes its texts: the bytes of
/// each message of the server go to `decode_backend` with it.
pub fn get_session_text(state: LoginState(text)) -> SessionText(text) {
  session_text(state.config)
}

/// Takes the next message of the server.
///
/// A NoticeResponse is kept at any step, and an ErrorResponse ends the
/// login at any step.
///
/// ## Parameters
///
/// - `state`: the state from `start` or from the last `step`
/// - `message`: the next message of the server
///
/// ## Returns
///
/// - `Ok(Continue(state, reply))`: send the reply, if any, and go on
/// - `Ok(LoggedIn(outcome))`: the login is done
/// - `Error(LoginError)`: the login failed
pub fn step(
  state: LoginState(text),
  message: BackendEvent(text),
) -> Result(LoginStep(text), LoginError(text)) {
  case message {
    Reply(ErrorResponse(report:)) -> Error(ServerRejectedLogin(report))
    NoticeResponse(report:) -> Ok(Continue(add_notice(state, report), None))
    Reply(response) -> handle_stage_step(state, response)
  }
}

// The bytes of a login message ------------------------------------------------

/// Writes a login message as the bytes to send. The layouts are the ones
/// of the PostgreSQL documentation, chapter "Frontend/Backend Protocol",
/// section "Message Formats".
///
/// The function cannot fail. The values of each message are checked when
/// the login makes it, so its length field holds its length:
///
/// - StartupMessage: `new` refuses a zero byte, an empty or repeated name,
///   and a length above 2147483647 (`StartupMessageTooLong`).
/// - PasswordMessage: at most `longest_password` bytes and no zero byte,
///   or an MD5 hash of 35 characters.
/// - SASLInitialResponse: a client nonce of at most `longest_client_nonce()`
///   bytes, so a length field of at most 880: 4 for itself, 19 for
///   `SCRAM-SHA-256-PLUS` and its zero byte, 4 for the data length, 24 for
///   the gs2-header `p=tls-server-end-point,,`, 5 for `n=,r=`, and 824
///   for the nonce in base64.
/// - SASLResponse: a channel binding hash of at most 64 bytes (SHA-512)
///   and a server nonce of at most `scram.longest_server_nonce()` bytes,
///   so a length field of at most `scram.longest_sasl_message` (1024): 4
///   for itself, 122 for `c=` and the gs2-header with the hash in base64,
///   3 for `,r=`, 848 for the server nonce, and 47 for `,p=` and the
///   proof in base64.
///
/// ## Parameters
///
/// - `message`: a message from `start` or `step`
///
/// ## Returns
///
/// The whole message, with its type byte (if it has one) and its length.
pub fn serialize_login_message(message: LoginMessage(text)) -> BitArray {
  case message {
    StartupMessage(config:) -> serialize_startup_message_bytes(config)
    PasswordMessage(password:) ->
      format_typed_message("p", <<password:utf8, 0>>)
    SaslInitialResponse(mechanism:, first:) ->
      serialize_client_first(first, mechanism)
    SaslResponse(final:) ->
      format_typed_message("p", format_client_final_message(final))
  }
}

fn initial_state(
  config: LoginConfig(text),
  client_nonce: ClientNonce,
  server_certificate: Option(BitArray),
) -> LoginState(text) {
  let progress = Progress(False, protocol_version(config), [], new(), None, [])
  LoginState(
    AwaitingLoginRequest,
    config,
    client_nonce,
    server_certificate,
    progress,
  )
}

fn add_notice(
  state: LoginState(text),
  report: ServerReport(text),
) -> LoginState(text) {
  let progress = state.progress
  LoginState(
    ..state,
    progress: Progress(..progress, notices: [report, ..progress.notices]),
  )
}

fn handle_stage_step(
  state: LoginState(text),
  message: BackendMessage(text),
) -> Result(LoginStep(text), LoginError(text)) {
  case state.stage {
    AwaitingLoginRequest -> get_login_request(state, message)
    AwaitingServerFirst(mechanism:, first:) ->
      get_server_first(state, mechanism, first, message)
    AwaitingServerFinal(final:) -> get_server_final(state, final, message)
    AwaitingAuthenticationOk -> handle_authentication_success(state, message)
    AwaitingReadyForQuery -> handle_ready_for_query(state, message)
  }
}

fn get_login_request(
  state: LoginState(text),
  message: BackendMessage(text),
) -> Result(LoginStep(text), LoginError(text)) {
  case message {
    NegotiateProtocolVersion(major, minor, options) ->
      negotiate(state, message, major, minor, options)
    AuthenticationOk -> authenticate_trust(state)
    AuthenticationCleartextPassword -> authenticate_cleartext(state)
    AuthenticationMd5Password(salt:) -> authenticate_md5(state, salt)
    AuthenticationSasl(mechanisms:) -> authenticate_sasl(state, mechanisms)
    AuthenticationKerberosV5 -> Error(UnsupportedLoginMethod(KerberosV5Login))
    AuthenticationGss -> Error(UnsupportedLoginMethod(GssLogin))
    AuthenticationSspi -> Error(UnsupportedLoginMethod(SspiLogin))
    _ -> Error(UnexpectedMessage(message))
  }
}

/// The server sends NegotiateProtocolVersion at most once, before the
/// login request.
fn negotiate(
  state: LoginState(text),
  message: BackendMessage(text),
  major: Int,
  minor: Int,
  options: List(String),
) -> Result(LoginStep(text), LoginError(text)) {
  let progress = state.progress
  use <- guard(progress.negotiated, Error(UnexpectedMessage(message)))
  use version <- try(get_negotiated_version(
    progress.protocol_version,
    major,
    minor,
  ))
  let progress =
    Progress(
      ..progress,
      negotiated: True,
      protocol_version: version,
      unrecognized_options: options,
    )
  Ok(Continue(LoginState(..state, progress:), None))
}

fn get_negotiated_version(
  asked: ProtocolVersion,
  major: Int,
  minor: Int,
) -> Result(ProtocolVersion, LoginError(text)) {
  case major, minor, asked {
    3, 0, _ -> Ok(Protocol30)
    3, 2, Protocol32 -> Ok(Protocol32)
    _, _, _ -> Error(UnsupportedProtocolVersion(major, minor))
  }
}

fn authenticate_trust(
  state: LoginState(text),
) -> Result(LoginStep(text), LoginError(text)) {
  let required = get_channel_binding(state.config) == RequireChannelBinding
  use <- guard(required, Error(ChannelBindingNotOffered(TrustLogin)))
  continue(state, AwaitingReadyForQuery, None)
}

fn authenticate_cleartext(
  state: LoginState(text),
) -> Result(LoginStep(text), LoginError(text)) {
  use password <- try(get_unbound_password(state, CleartextLogin))
  use password <- try(validate_password_length(password))
  continue(state, AwaitingAuthenticationOk, Some(PasswordMessage(password)))
}

/// The one check of the limit `longest_password`, on the text that the
/// password gives for the PasswordMessage. `new` does not check it: the
/// login method is not known before the server asks, and only the
/// cleartext login sends the password.
fn validate_password_length(
  password: String,
) -> Result(String, LoginError(text)) {
  let length = string.byte_size(password)
  use <- guard(length > longest_password, Error(PasswordTooLong(length)))
  Ok(password)
}

fn authenticate_md5(
  state: LoginState(text),
  salt: BitArray,
) -> Result(LoginStep(text), LoginError(text)) {
  use password <- try(get_unbound_password(state, Md5Login))
  let inner = serialize_md5(<<password:utf8, user(state.config):utf8>>)
  let hashed = "md5" <> serialize_md5(<<inner:utf8, salt:bits>>)
  continue(state, AwaitingAuthenticationOk, Some(PasswordMessage(hashed)))
}

fn serialize_md5(bytes: BitArray) -> String {
  hash(Md5, bytes) |> base16_encode |> lowercase
}

/// The password for a method that does not bind to the channel. libpq's
/// `check_expected_areq` sends no password for one when channel binding
/// is required.
fn get_unbound_password(
  state: LoginState(text),
  method: LoginMethod,
) -> Result(String, LoginError(text)) {
  let required = get_channel_binding(state.config) == RequireChannelBinding
  use <- guard(required, Error(ChannelBindingNotOffered(method)))
  load_password(create_login_password(state.config), method)
}

/// Reads the password when the server asks for it. libpq refuses an empty
/// password too ("no password supplied").
fn load_password(
  password: Password,
  method: LoginMethod,
) -> Result(String, LoginError(text)) {
  case format_password_text(password) {
    Some(text) -> validate_supplied_password(text, method)
    None -> Error(PasswordRequired(method))
  }
}

fn validate_supplied_password(
  text: String,
  method: LoginMethod,
) -> Result(String, LoginError(text)) {
  use <- guard(text == "", Error(PasswordRequired(method)))
  use _ <- try(
    validate_password_text(text) |> replace_error(PasswordHasZeroByte),
  )
  Ok(text)
}

fn authenticate_sasl(
  state: LoginState(text),
  mechanisms: List(String),
) -> Result(LoginStep(text), LoginError(text)) {
  use binding <- try(find_channel_binding(state, mechanisms))
  let mechanism = format_mechanism_name(binding)
  let first = client_first(scram_user_name, state.client_nonce.bytes, binding)
  let reply = SaslInitialResponse(mechanism, first)
  continue(state, AwaitingServerFirst(mechanism, first), Some(reply))
}

fn format_mechanism_name(binding: ChannelBinding) -> String {
  case binding {
    ServerEndPoint(_) -> scram_plus_mechanism
    ClientWithoutChannelBinding | ServerWithoutChannelBinding -> scram_mechanism
  }
}

/// Chooses the mechanism and its channel binding as libpq's
/// `pg_SASL_init` (`fe-auth.c`) does.
fn find_channel_binding(
  state: LoginState(text),
  mechanisms: List(String),
) -> Result(ChannelBinding, LoginError(text)) {
  case state.server_certificate {
    None -> get_binding_without_tls(mechanisms)
    Some(certificate) ->
      get_binding_with_tls(
        get_channel_binding(state.config),
        certificate,
        mechanisms,
      )
  }
}

/// `start` refuses `RequireChannelBinding` with no TLS, so it cannot reach
/// this function.
fn get_binding_without_tls(
  mechanisms: List(String),
) -> Result(ChannelBinding, LoginError(text)) {
  use <- guard(contains(mechanisms, scram_plus_mechanism), {
    Error(ChannelBindingOfferedWithoutTls)
  })
  get_scram_without_plus(mechanisms, ClientWithoutChannelBinding)
}

fn get_binding_with_tls(
  setting: ChannelBindingSetting,
  certificate: BitArray,
  mechanisms: List(String),
) -> Result(ChannelBinding, LoginError(text)) {
  let offers_plus = contains(mechanisms, scram_plus_mechanism)
  get_tls_binding(setting, offers_plus, mechanisms, certificate)
}

fn get_scram_without_plus(
  mechanisms: List(String),
  binding: ChannelBinding,
) -> Result(ChannelBinding, LoginError(text)) {
  use <- guard(!contains(mechanisms, scram_mechanism), {
    Error(UnsupportedLoginMethod(SaslLogin(mechanisms)))
  })
  Ok(binding)
}

fn get_end_point_binding(
  certificate: BitArray,
) -> Result(ChannelBinding, LoginError(text)) {
  create_server_end_point_hash(certificate)
  |> map(ServerEndPoint)
  |> map_error(CertificateHashFailed)
}

fn get_server_first(
  state: LoginState(text),
  mechanism: String,
  first: ClientFirst,
  message: BackendMessage(text),
) -> Result(LoginStep(text), LoginError(text)) {
  case message {
    AuthenticationSaslContinue(data:) ->
      get_scram_proof(state, mechanism, first, data)
    _ -> Error(UnexpectedMessage(message))
  }
}

fn get_scram_proof(
  state: LoginState(text),
  mechanism: String,
  first: ClientFirst,
  data: BitArray,
) -> Result(LoginStep(text), LoginError(text)) {
  let method = ScramLogin(mechanism)
  use password <- try(load_password(create_login_password(state.config), method))
  use final <- try(
    get_client_final(first, password, data) |> map_error(ScramServerFirstFailed),
  )
  let reply = SaslResponse(final)
  continue(state, AwaitingServerFinal(final), Some(reply))
}

/// A server that sends AuthenticationOk before its SASLFinal has not proved
/// that it knows the password's key, so that is an unexpected message.
fn get_server_final(
  state: LoginState(text),
  final: ClientFinal,
  message: BackendMessage(text),
) -> Result(LoginStep(text), LoginError(text)) {
  case message {
    AuthenticationSaslFinal(data:) -> {
      use _ <- try(
        validate_server_final(final, data) |> map_error(ScramServerFinalFailed),
      )
      continue(state, AwaitingAuthenticationOk, None)
    }
    _ -> Error(UnexpectedMessage(message))
  }
}

fn handle_authentication_success(
  state: LoginState(text),
  message: BackendMessage(text),
) -> Result(LoginStep(text), LoginError(text)) {
  case message {
    AuthenticationOk -> continue(state, AwaitingReadyForQuery, None)
    _ -> Error(UnexpectedMessage(message))
  }
}

fn handle_ready_for_query(
  state: LoginState(text),
  message: BackendMessage(text),
) -> Result(LoginStep(text), LoginError(text)) {
  let progress = state.progress
  handle_ready_message(message, progress, state)
}

fn apply_progress(
  state: LoginState(text),
  progress: Progress(text),
) -> Result(LoginStep(text), LoginError(text)) {
  Ok(Continue(LoginState(..state, progress:), None))
}

fn outcome(
  progress: Progress(text),
  status: TransactionStatus,
) -> LoginOutcome(text) {
  LoginOutcome(
    parameters: progress.parameters,
    cancel_key: progress.cancel_key,
    protocol_version: progress.protocol_version,
    unrecognized_options: progress.unrecognized_options,
    notices: reverse(progress.notices),
    transaction_status: status,
  )
}

fn continue(
  state: LoginState(text),
  stage: Stage,
  reply: Option(LoginMessage(text)),
) -> Result(LoginStep(text), LoginError(text)) {
  Ok(Continue(LoginState(..state, stage:), reply))
}

/// The StartupMessage has no type byte: the length, the protocol version,
/// each name and value with its zero byte, then a zero byte.
fn serialize_startup_message_bytes(config: LoginConfig(text)) -> BitArray {
  let fields = [#("user", user(config)), ..parameters(config)]
  let body = <<
    get_version_code(protocol_version(config)):32,
    concat(map_list(fields, serialize_parameter_bytes)):bits,
    0,
  >>
  let length = byte_size(body) + 4
  <<length:32, body:bits>>
}

fn serialize_parameter_bytes(parameter: #(String, String)) -> BitArray {
  <<parameter.0:utf8, 0, parameter.1:utf8, 0>>
}

fn get_version_code(version: ProtocolVersion) -> Int {
  case version {
    Protocol30 -> 196_608
    Protocol32 -> 196_610
  }
}

/// A message with a type byte: the byte, the length, the body. The length
/// field counts itself and the body, not the type byte.
fn format_typed_message(type_byte: String, body: BitArray) -> BitArray {
  let length = byte_size(body) + 4
  <<type_byte:utf8, length:32, body:bits>>
}

fn serialize_client_first(first: ClientFirst, mechanism: String) {
  let data = format_client_first_message(first)
  let data_length = byte_size(data)
  format_typed_message("p", <<mechanism:utf8, 0, data_length:32, data:bits>>)
}

fn validate_non_plus(mechanisms: List(String)) {
  use _ <- try(get_scram_without_plus(mechanisms, ClientWithoutChannelBinding))
  Error(ChannelBindingNotOffered(SaslLogin(mechanisms)))
}

fn get_tls_binding(
  setting: ChannelBindingSetting,
  offers_plus: Bool,
  mechanisms: List(String),
  certificate: BitArray,
) {
  case setting, offers_plus {
    DisableChannelBinding, _ ->
      get_scram_without_plus(mechanisms, ClientWithoutChannelBinding)
    PreferChannelBinding, True | RequireChannelBinding, True ->
      get_end_point_binding(certificate)
    PreferChannelBinding, False ->
      get_scram_without_plus(mechanisms, ServerWithoutChannelBinding)
    RequireChannelBinding, False -> validate_non_plus(mechanisms)
  }
}

fn handle_status(
  progress: Progress(text),
  name: String,
  value: text,
  state: LoginState(text),
) {
  let server_parameters = insert(progress.parameters, name, value)
  apply_progress(state, Progress(..progress, parameters: server_parameters))
}

fn handle_key(
  state: LoginState(text),
  progress: Progress(text),
  process_id,
  secret_key,
) {
  let cancel_key = Some(CancelKey(process_id:, secret_key:))
  apply_progress(state, Progress(..progress, cancel_key:))
}

fn handle_ready_message(
  message: BackendMessage(text),
  progress: Progress(text),
  state: LoginState(text),
) {
  case message {
    ParameterStatus(name:, value:) ->
      handle_status(progress, name, value, state)
    BackendKeyData(process_id:, secret_key:) ->
      handle_key(state, progress, process_id, secret_key)
    ReadyForQuery(status:) -> Ok(LoggedIn(outcome(progress, status)))
    _ -> Error(UnexpectedMessage(message))
  }
}
