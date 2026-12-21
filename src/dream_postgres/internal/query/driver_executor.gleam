//// The executor of a driver connection: the three calls of a runner,
//// made with a connection process and the type catalog, with the error of
//// each driver call mapped to the client reason that says the same thing.

import dream_postgres/error.{
  type CatalogFault, type CertificateFault, type ConfigFault,
  type ConnectFailure, type ListenerStartFailure, type LostReason,
  type MessageFault, type PoolStartFailure, type ProtocolStep, type Reason,
  type RequestFault, type ScramFault, type ServerError, type ServerMessageKind,
  AuthenticationCleartextPassword, AuthenticationGss, AuthenticationGssContinue,
  AuthenticationKerberosV5, AuthenticationMd5Password, AuthenticationOk,
  AuthenticationSasl, AuthenticationSaslContinue, AuthenticationSaslFinal,
  AuthenticationSspi, BackendKeyData, BindComplete, BytesBeforeTlsHandshake,
  CatalogProcessDown, CertificateHostMismatch, ChannelBindingRequiresTls,
  ClientEncodingChanged, CloseComplete, ClosedByServer, CommandComplete,
  ConnectionBroke, ConnectionRefused, CopyBothResponse, CopyData, CopyDone,
  CopyInResponse, CopyNotRunning, CopyOutResponse, CopyStatementRefused, DataRow,
  EmptyQueryResponse, ErrorResponse, FunctionCallResponse, HostNotFound,
  InvalidConfig, InvalidMessageBody, InvalidMessageLength, InvalidPoolSize,
  InvalidReportNumber, InvalidSecretKeyLength, InvalidUtf8, ListenerInitFailed,
  ListenerProcessExited, ListenerStartFailed, ListenerStartTimedOut,
  ListenerStopped, MessageTooLong, MissingReportField, NegotiateProtocolVersion,
  NoConnection, NoData, NoticeResponse, NotificationResponse, NumberOutOfRange,
  OsError, OsRefused, ParameterDescription, ParameterStatus, ParseComplete,
  PoolHasNoDatabase, PoolInitFailed, PoolProcessExited, PoolStartFailed,
  PoolStartTimedOut, PortalSuspended, QueryTimeout, ReadingSqlRows,
  ReadyForQuery, RequestNotWritable, Reset, RowDescription, ScramFailed,
  SecretKeyLengthOutOfRange, Server, ServerHasNoTls, SetupProcessExited,
  SqlStatementFailed, StatementChangedDuringRun, TlsAlert, TooManyItems,
  UndecodableLoginMessage, UndecodableServerMessage, UnexpectedCatalogAnswer,
  UnexpectedListenAnswer, UnexpectedLoginMessage, UnknownAuthenticationRequest,
  UnknownFormatCode, UnknownMessageType, UnknownTransactionStatus, UnknownType,
  UnreadableCatalog, ZeroByteInString,
}
import dream_postgres/internal/driver/catalog.{type Catalog, type CatalogError}
import dream_postgres/internal/driver/catalog_table.{type RowError}
import dream_postgres/internal/driver/channel_binding.{type CertificateError}
import dream_postgres/internal/driver/connection/call.{type Connection}
import dream_postgres/internal/driver/connection/event.{
  type ConnectError, type ConnectionEnd, type LossReason, LoginRequiresTls,
  LoginSocketFailed, LoginUndecodable, ProtocolViolation, ServerEndedConnection,
  ServerStoppedReading, SetupExited, SocketFailed, TransportRefused,
} as connection_event
import dream_postgres/internal/driver/connection/extended_query.{
  load_current_type, prepare, run,
}
import dream_postgres/internal/driver/connection/outcome.{
  type Outcome, type Violation, UndecodableMessage,
} as connection_outcome
import dream_postgres/internal/driver/connection/request_failure.{
  type ChunkError, type ConnectionStateError, type CopyError,
  type FixedStatementError, type PrepareError, type RequestFailure,
  type RunError, type SimpleQueryError, AppFailed, ChunkCopyNotRunning,
  ChunkFailed, ChunkRefused, ConnectionEnded, CopyFailed, CopyNotConnected,
  CopyRefused, CopyUnencodable, DeadlinePassed, FixedStatementAnswerUnexpected,
  FixedStatementFailed, FixedStatementNotConnected, FixedStatementRefused,
  NoAnswerInTime, PrepareFailed, PrepareNotConnected, PrepareRefused,
  PrepareUnencodable, ProcessGone, RunCopyRefused, RunNotConnected, RunRefused,
  RunStatementChanged, RunUnencodable, SimpleQueryCopyRefused, SimpleQueryFailed,
  SimpleQueryNotConnected, SimpleQueryRefused, SimpleQueryRequestFailed,
  SimpleQueryUnencodable,
} as connection_request_failure
import dream_postgres/internal/driver/connection/statement.{
  type Statement, named, set_span_text,
} as connection_statement
import dream_postgres/internal/driver/deadline.{type RequestDeadline}
import dream_postgres/internal/driver/listener.{
  type UnsubscribeError, ListenerGone, ListenerNotStarted,
}
import dream_postgres/internal/driver/listener/process_message.{
  type ListenFailure, type ListenerError, ChannelHasZeroByte,
  ListenAnswerUnexpected, ListenDeadlinePassed, ListenRefused,
  ListenerConnectionDown, ListenerProcessDown, SubscribeFailed,
}
import dream_postgres/internal/driver/login.{
  type LoginError, type LoginMethod, CleartextLogin, GssLogin, KerberosV5Login,
  Md5Login, SaslLogin, ScramLogin, ScramServerFinalFailed,
  ScramServerFirstFailed, ServerRejectedLogin, SspiLogin, TrustLogin,
  UnexpectedMessage,
}
import dream_postgres/internal/driver/login/login_config.{type ConfigError}
import dream_postgres/internal/driver/message.{
  type BackendMessage, type EncodeError, type ProtocolError, type ServerReport,
  get_report_with_string_texts,
}
import dream_postgres/internal/driver/pool/pool_failure.{
  type HoldError, type StartError, HoldDeadlinePassed, InvalidSize, NoDatabase,
  PoolProcessStartFailed,
}
import dream_postgres/internal/driver/query/step.{
  type Phase, ReadingSimpleQueryRows,
} as query_step
import dream_postgres/internal/driver/scram.{
  type ServerFinalError, type ServerFirstError,
}
import dream_postgres/internal/driver/transport.{
  type AddressError, type SendError, type SocketError, type TlsFailure,
  type TransportError, BytesBeforeTls, ConnectRefused, ConnectUnlisted,
  ConnectionReset, DnsLookupFailed, HostNameMismatch, OtherTlsFailure,
  SendFailed, ServerRefusedTls, SocketClosed,
}
import dream_postgres/internal/error/failure.{create_queryless_failure}
import dream_postgres/internal/error/report.{report_to_server_error}
import dream_postgres/internal/query/query_end.{
  get_from_deadline, get_next_call_deadline,
}
import dream_postgres/internal/query/runner.{
  type Executor, type RunFailure, Executor, RunFailed, StatementChanged,
}
import dream_postgres/internal/recorder/secrets.{type Secrets}
import dream_postgres/posix.{type Posix, get_codes, get_name}
import gleam/erlang/process.{type ExitReason, Abnormal, Killed, Normal}
import gleam/function.{identity}
import gleam/list.{find}
import gleam/option.{type Option, None, Some, is_some}
import gleam/otp/actor.{InitExited, InitFailed, InitTimeout}
import gleam/result.{map, map_error, try, unwrap}
import gleam/string.{inspect, join}

/// The server a connection talks to, for the connect failures of a
/// connection that has not logged in yet.
pub type Endpoint {
  Endpoint(host: String, port: Int)
}

/// The executor that runs each call on the connection, and describes each
/// type with the catalog. All the calls of the executor share one
/// deadline, which starts here: each call gets the time that is left, and
/// no call starts after it. With an `Unbounded` deadline, each call waits
/// until the server answers. The name of a query goes to the driver with
/// its SQL, so the span of the statement carries it.
pub fn executor(
  catalog: Catalog,
  endpoint: Endpoint,
  secrets: Secrets,
  deadline: RequestDeadline,
  connection: Connection(String),
) -> Executor {
  let query_end = get_from_deadline(deadline)
  Executor(
    prepare: fn(sql, name) {
      prepare_statement(sql, name, query_end, secrets, connection, endpoint)
    },
    describe_current: fn(sql, name) {
      load_statement_type(sql, name, query_end, secrets, connection, endpoint)
    },
    describe_type: load_description(_, query_end, catalog, connection, endpoint),
    run: fn(sql, name, parameters, result_formats) {
      run_statement(
        sql,
        name,
        parameters,
        result_formats,
        query_end,
        secrets,
        connection,
        endpoint,
      )
    },
  )
}

/// The driver statement of SQL, with the name of its query when it has
/// one. Each statement that goes to the driver is made here, so this is
/// the one place where the text of its trace span is set: the SQL with
/// the text secrets of the config replaced.
pub fn statement(
  sql: String,
  name: Option(String),
  secrets: Secrets,
) -> Statement(String) {
  let spanned =
    connection_statement.statement(sql)
    |> set_span_text(text: secrets.apply_text_replacements(secrets, sql))
  case name {
    Some(name) -> named(spanned, name)
    None -> spanned
  }
}

// A changed statement goes back to the runner, which checks it again.
pub fn run_failure(
  run_error: RunError(String),
  endpoint: Endpoint,
) -> RunFailure {
  case run_error {
    RunStatementChanged(description:) -> StatementChanged(description:)
    connection_request_failure.RunFailed(..)
    | RunNotConnected(..)
    | RunUnencodable(..)
    | RunRefused(..)
    | RunCopyRefused -> RunFailed(run_error_reason(run_error, endpoint))
  }
}

/// The client reason of a request that failed on its connection.
pub fn create_request_failure_reason(
  failure: RequestFailure(text),
  read_text: fn(text) -> String,
) -> Reason {
  case failure {
    connection_request_failure.ConnectionProcessDown ->
      error.ConnectionProcessDown
    DeadlinePassed(cancelled:) -> QueryTimeout(stopped_on_server: cancelled)
    ConnectionEnded(end:) -> create_connection_end_reason(end, read_text)
  }
}

/// The client reason of a connection that ended.
pub fn create_connection_end_reason(
  end: ConnectionEnd(text),
  read_text: fn(text) -> String,
) -> Reason {
  case end {
    connection_event.ConnectionLost(reason:) ->
      error.ConnectionLost(loss_reason(reason))
    ServerEndedConnection(report:) ->
      Server(create_server_error(report, read_text))
    ProtocolViolation(violation:) -> create_violation_reason(violation)
  }
}

/// The client reason of a failed `prepare`.
pub fn create_prepare_error_reason(
  prepare_error: PrepareError(text),
  endpoint: Endpoint,
  read_text: fn(text) -> String,
) -> Reason {
  case prepare_error {
    PrepareFailed(failure:) -> create_request_failure_reason(failure, read_text)
    PrepareNotConnected(error: connect_error) ->
      create_not_connected_reason(connect_error, endpoint, read_text)
    PrepareUnencodable(error: encode_error) ->
      RequestNotWritable(request_fault(encode_error))
    PrepareRefused(report:, transaction_status: _) ->
      Server(create_server_error(report, read_text))
  }
}

/// The client reason of a failed `run`.
pub fn run_error_reason(
  run_error: RunError(String),
  endpoint: Endpoint,
) -> Reason {
  case run_error {
    connection_request_failure.RunFailed(failure:) ->
      create_request_failure_reason(failure, identity)
    RunNotConnected(error: connect_error) ->
      create_not_connected_reason(connect_error, endpoint, identity)
    RunUnencodable(error: encode_error) ->
      RequestNotWritable(request_fault(encode_error))
    RunRefused(report:, transaction_status: _) ->
      Server(report_to_server_error(report))
    RunCopyRefused -> CopyStatementRefused(statements_run: 0)
    RunStatementChanged(description: _) -> StatementChangedDuringRun
  }
}

/// The client reason of a failed `run_simple_query`.
pub fn create_simple_query_error_reason(
  simple_query_error: SimpleQueryError(String),
  endpoint: Endpoint,
) -> Reason {
  case simple_query_error {
    SimpleQueryRequestFailed(failure:) ->
      create_request_failure_reason(failure, identity)
    SimpleQueryNotConnected(error: connect_error) ->
      create_not_connected_reason(connect_error, endpoint, identity)
    SimpleQueryUnencodable(error: encode_error) ->
      RequestNotWritable(request_fault(encode_error))
    SimpleQueryRefused(report:, transaction_status: _) ->
      Server(report_to_server_error(report))
    SimpleQueryFailed(completed:, report:, transaction_status: _) ->
      SqlStatementFailed(
        statements_run: list.length(completed),
        server_error: report_to_server_error(report),
      )
    SimpleQueryCopyRefused(completed:) ->
      CopyStatementRefused(statements_run: list.length(completed))
  }
}

/// The client reason of a failed COPY. The function of the COPY fails
/// with a client reason already, and a driver error gives the reason that
/// says the same thing.
pub fn copy_error_reason(
  copy_error: CopyError(Reason, String),
  endpoint: Endpoint,
) -> Reason {
  case copy_error {
    AppFailed(reason:) -> reason
    CopyFailed(failure:) -> create_request_failure_reason(failure, identity)
    CopyNotConnected(error: connect_error) ->
      create_not_connected_reason(connect_error, endpoint, identity)
    CopyUnencodable(error: encode_error) ->
      RequestNotWritable(request_fault(encode_error))
    CopyRefused(report:, transaction_status: _) ->
      Server(report_to_server_error(report))
    connection_request_failure.CopyNotStarted(completed:) ->
      error.CopyNotStarted(statement_ran: is_some(completed))
  }
}

/// The client reason of a chunk that the COPY did not take.
pub fn create_chunk_error_reason(chunk_error: ChunkError(String)) -> Reason {
  case chunk_error {
    ChunkFailed(failure:) -> create_request_failure_reason(failure, identity)
    ChunkCopyNotRunning -> CopyNotRunning
    ChunkRefused(report:, transaction_status: _) ->
      Server(report_to_server_error(report))
  }
}

/// The client reason of a state question that the connection process did
/// not answer.
pub fn create_connection_state_error_reason(
  state_error: ConnectionStateError,
) -> Reason {
  case state_error {
    ProcessGone -> error.ConnectionProcessDown
    NoAnswerInTime -> QueryTimeout(stopped_on_server: False)
  }
}

/// The client reason of a failed catalog query.
pub fn create_fixed_statement_error_reason(
  fixed_statement_error: FixedStatementError(String),
  endpoint: Endpoint,
) -> Reason {
  case fixed_statement_error {
    FixedStatementFailed(failure:) ->
      create_request_failure_reason(failure, identity)
    FixedStatementNotConnected(error: connect_error) ->
      create_not_connected_reason(connect_error, endpoint, identity)
    FixedStatementRefused(report:, transaction_status: _) ->
      Server(report_to_server_error(report))
    FixedStatementAnswerUnexpected -> UnreadableCatalog(UnexpectedCatalogAnswer)
  }
}

/// The client reason of a catalog error. A catalog query that failed on
/// the connection gives the reason of its run error.
pub fn create_catalog_error_reason(
  catalog_error: CatalogError,
  endpoint: Endpoint,
) -> Reason {
  case catalog_error {
    catalog.UnknownType(type_id:) -> UnknownType(type_id:)
    catalog.LoadFailed(error: fixed_statement_error) ->
      create_fixed_statement_error_reason(fixed_statement_error, endpoint)
    catalog.UnreadableCatalog(error: row_error) ->
      UnreadableCatalog(catalog_fault(row_error))
    catalog.CatalogProcessDown -> CatalogProcessDown
  }
}

// --- Pools and connects ----------------------------------------------------------

/// The client reason of a checkout that gave no connection. `host` and
/// `port` are the server of the pool, for a connect error.
pub fn create_checkout_error_reason(
  checkout_error: HoldError,
  host: String,
  port: Int,
) -> Reason {
  case checkout_error {
    HoldDeadlinePassed -> NoConnection
    pool_failure.ConnectFailed(error: connect_error) ->
      error.ConnectFailed(create_connect_failure(connect_error, host, port))
    pool_failure.PoolStopped -> error.PoolStopped
    NoDatabase -> PoolHasNoDatabase
  }
}

/// Both config validation and process startup report the same typed cause.
pub fn create_pool_start_failure(start_error: StartError) {
  create_queryless_failure(start_error_reason(start_error))
}

/// The client reason of a pool that did not start.
pub fn start_error_reason(start_error: StartError) -> Reason {
  case start_error {
    InvalidSize(size:) -> InvalidConfig(InvalidPoolSize(size:))
    pool_failure.InvalidHealthCheckInterval(milliseconds:) ->
      InvalidConfig(error.InvalidHealthCheckInterval(milliseconds:))
    PoolProcessStartFailed(error: actor_error) ->
      PoolStartFailed(pool_start_failure(actor_error))
  }
}

// --- Listeners --------------------------------------------------------------------

/// The client reason of a `LISTEN` that failed on a session that is up.
pub fn create_listen_failure_reason(failure: ListenFailure) -> Reason {
  case failure {
    ListenRefused(report:, transaction_status: _) ->
      Server(report_to_server_error(report))
    ListenAnswerUnexpected -> UnexpectedListenAnswer
    ListenDeadlinePassed(cancelled:) ->
      QueryTimeout(stopped_on_server: cancelled)
    ChannelHasZeroByte ->
      RequestNotWritable(ZeroByteInString(field: "channel name"))
    ListenerConnectionDown -> error.ConnectionProcessDown
  }
}

/// The client reason of a subscribe that the listener refused.
pub fn create_listener_error_reason(listener_error: ListenerError) -> Reason {
  case listener_error {
    process_message.ChannelTooLong(channel:) -> error.ChannelTooLong(channel:)
    process_message.SubscriberHasNoProcess -> error.SubscriberHasNoProcess
    SubscribeFailed(error: failure) -> create_listen_failure_reason(failure)
    ListenerProcessDown -> ListenerStopped
  }
}

/// The client reason of an unsubscribe that failed.
pub fn create_unsubscribe_error_reason(
  unsubscribe_error: UnsubscribeError,
) -> Reason {
  case unsubscribe_error {
    ListenerGone -> ListenerStopped
  }
}

/// The client reason of a listener that did not start. `host` and `port`
/// are the server of the listener, for a connect error.
pub fn create_listener_start_error_reason(
  start_error: listener.StartError,
  host: String,
  port: Int,
) -> Reason {
  case start_error {
    listener.ConnectFailed(error: connect_error) ->
      error.ConnectFailed(create_connect_failure(connect_error, host, port))
    ListenerNotStarted(error: actor_error) ->
      ListenerStartFailed(listener_start_failure(actor_error))
  }
}

/// The config fault of an address that the transport refused.
pub fn address_fault(address_error: AddressError) -> ConfigFault {
  case address_error {
    transport.InvalidHost(host:) -> error.InvalidHost(host:)
    transport.InvalidPort(port:) -> error.InvalidPort(port:)
  }
}

/// The config fault of login settings that the driver refused.
pub fn login_config_fault(config_error: ConfigError) -> ConfigFault {
  case config_error {
    login_config.EmptyUser -> error.EmptyUser
    login_config.ZeroByteInPassword -> error.ZeroByteInPassword
    login_config.ZeroByteInParameter(name:) -> error.ZeroByteInParameter(name:)
    login_config.EmptyParameterName -> error.EmptyParameterName
    login_config.DuplicateParameter(name:) -> error.DuplicateParameter(name:)
    login_config.UnsupportedClientEncoding(value:) ->
      error.UnsupportedClientEncoding(value:)
    login_config.StartupMessageTooLong(length:) ->
      error.StartupMessageTooLong(length:)
  }
}

/// The client connect failure of a connect error of the driver. `host`
/// and `port` are the server that the connection asked for.
pub fn create_connect_failure(
  connect_error: ConnectError(String),
  host: String,
  port: Int,
) -> ConnectFailure {
  get_connect_failure_of(connect_error, host, port, identity)
}

/// The client connect failure of a connect error of the driver, with each
/// text of the session made a `String` by `read_text`.
pub fn get_connect_failure_of(
  connect_error: ConnectError(text),
  host: String,
  port: Int,
  read_text: fn(text) -> String,
) -> ConnectFailure {
  case connect_error {
    TransportRefused(error: transport_error) ->
      create_transport_connect_failure(transport_error, host, port)
    LoginSocketFailed(error: socket_error) ->
      ConnectionBroke(socket_lost_reason(socket_error))
    connection_event.LoginSendFailed(error: send_error) ->
      error.LoginSendFailed(send_lost_reason(send_error))
    LoginRequiresTls -> ChannelBindingRequiresTls
    connection_event.LoginRefused(error: login_error) ->
      create_login_failure(login_error, read_text)
    LoginUndecodable(error: protocol_error) ->
      UndecodableLoginMessage(message_fault(protocol_error))
    connection_event.SetupTimedOut -> error.SetupTimedOut
    SetupExited -> SetupProcessExited
  }
}

/// The server error of a report, with each text of the session made a
/// `String` by `read_text`.
fn create_server_error(
  report: ServerReport(text),
  read_text: fn(text) -> String,
) -> ServerError {
  get_report_with_string_texts(report, read_text)
  |> report_to_server_error
}

fn create_not_connected_reason(
  connect_error: ConnectError(text),
  endpoint: Endpoint,
  read_text: fn(text) -> String,
) -> Reason {
  error.ConnectFailed(get_connect_failure_of(
    connect_error,
    endpoint.host,
    endpoint.port,
    read_text,
  ))
}

fn loss_reason(loss: LossReason) -> LostReason {
  case loss {
    SocketFailed(error: socket_error) -> socket_lost_reason(socket_error)
    ServerStoppedReading -> error.SendTimedOut
    connection_event.ClosedAfterDeadline -> error.ClosedAfterDeadline
  }
}

fn socket_lost_reason(socket_error: SocketError) -> LostReason {
  case socket_error {
    SocketClosed -> ClosedByServer
    ConnectionReset -> Reset
    transport.TlsAlertRaised(alert:) -> error.TlsAlertRaised(alert:)
    transport.Unlisted(reason:) -> OsError(create_posix_error(reason))
  }
}

fn send_lost_reason(send_error: SendError) -> LostReason {
  case send_error {
    transport.SendTimedOut -> error.SendTimedOut
    SendFailed(error: socket_error) -> socket_lost_reason(socket_error)
  }
}

// The posix error of an error name, for example `ehostunreach`. A name
// that the type does not list is `Unlisted(name)`.
fn create_posix_error(name: String) -> Posix {
  get_codes()
  |> find(has_posix_name(_, name))
  |> unwrap(posix.Unlisted(name:))
}

fn tls_failure(failure: TlsFailure) -> error.TlsFailure {
  case failure {
    HostNameMismatch -> CertificateHostMismatch
    transport.UnknownAuthority -> error.UnknownAuthority
    transport.CertificateExpired -> error.CertificateExpired
    transport.AuthorityFileUnreadable(path:, reason:) ->
      error.AuthorityFileUnreadable(path:, reason:)
    transport.AuthorityFileEmpty(path:) -> error.AuthorityFileEmpty(path:)
    OtherTlsFailure(reason:) -> TlsAlert(name: reason)
  }
}

fn create_violation_reason(violation: Violation(text)) -> Reason {
  case violation {
    UndecodableMessage(error: protocol_error) ->
      UndecodableServerMessage(message_fault(protocol_error))
    connection_outcome.UnexpectedServerMessage(error: unexpected) ->
      error.UnexpectedServerMessage(
        message: server_message_kind(unexpected.message),
        step: protocol_step(unexpected.phase),
      )
    connection_outcome.UnexpectedIdleMessage(message:) ->
      error.UnexpectedIdleMessage(server_message_kind(message))
  }
}

fn request_fault(encode_error: EncodeError) -> RequestFault {
  case encode_error {
    message.ZeroByteInString(field:) -> ZeroByteInString(field:)
    message.TooManyItems(field:, count:) -> TooManyItems(field:, count:)
    message.NumberOutOfRange(field:, value:) -> NumberOutOfRange(field:, value:)
    message.SecretKeyLengthOutOfRange(length:) ->
      SecretKeyLengthOutOfRange(length:)
    message.MessageTooLong(length:) -> MessageTooLong(length:)
  }
}

fn catalog_fault(row_error: RowError) -> CatalogFault {
  case row_error {
    catalog_table.UnreadableRow(row:) -> error.UnreadableRow(row:)
    catalog_table.UnknownTypeKind(type_id:, kind:) ->
      error.UnknownTypeKind(type_id:, kind:)
    catalog_table.MissingPart(type_id:, part_type_id:) ->
      error.MissingPart(type_id:, part_type_id:)
    catalog_table.CircularDomain(type_id:) -> error.CircularDomain(type_id:)
  }
}

fn message_fault(protocol_error: ProtocolError) -> MessageFault {
  case protocol_error {
    message.UnknownMessageType(type_byte:) -> UnknownMessageType(type_byte:)
    message.InvalidMessageLength(type_byte:, length:) ->
      InvalidMessageLength(type_byte:, length:)
    message.InvalidMessageBody(type_byte:) -> InvalidMessageBody(type_byte:)
    message.InvalidUtf8(type_byte:) -> InvalidUtf8(type_byte:)
    message.ClientEncodingChanged(value:) -> ClientEncodingChanged(value:)
    message.UnknownAuthenticationRequest(code:) ->
      UnknownAuthenticationRequest(code:)
    message.UnknownTransactionStatus(status_byte:) ->
      UnknownTransactionStatus(status_byte:)
    message.UnknownFormatCode(type_byte:, code:) ->
      UnknownFormatCode(type_byte:, code:)
    message.InvalidSecretKeyLength(length:) -> InvalidSecretKeyLength(length:)
    message.MissingReportField(type_byte:, field_code:) ->
      MissingReportField(type_byte:, field_code:)
    message.InvalidReportNumber(type_byte:, field_code:, value:) ->
      InvalidReportNumber(type_byte:, field_code:, value:)
  }
}

// The kind of a backend message. Its contents are not kept, because a
// DataRow or a CopyData holds the values of rows.
fn server_message_kind(
  backend_message: BackendMessage(text),
) -> ServerMessageKind {
  case backend_message {
    message.AuthenticationOk -> AuthenticationOk
    message.AuthenticationKerberosV5 -> AuthenticationKerberosV5
    message.AuthenticationCleartextPassword -> AuthenticationCleartextPassword
    message.AuthenticationMd5Password(..) -> AuthenticationMd5Password
    message.AuthenticationGss -> AuthenticationGss
    message.AuthenticationGssContinue(..) -> AuthenticationGssContinue
    message.AuthenticationSspi -> AuthenticationSspi
    message.AuthenticationSasl(..) -> AuthenticationSasl
    message.AuthenticationSaslContinue(..) -> AuthenticationSaslContinue
    message.AuthenticationSaslFinal(..) -> AuthenticationSaslFinal
    message.BackendKeyData(..) -> BackendKeyData
    message.BindComplete -> BindComplete
    message.CloseComplete -> CloseComplete
    message.CommandComplete(..) -> CommandComplete
    message.CopyDataFromServer(..) -> CopyData
    message.CopyDoneFromServer -> CopyDone
    message.CopyInResponse(..) -> CopyInResponse
    message.CopyOutResponse(..) -> CopyOutResponse
    message.CopyBothResponse(..) -> CopyBothResponse
    message.DataRow(..) -> DataRow
    message.EmptyQueryResponse -> EmptyQueryResponse
    message.ErrorResponse(..) -> ErrorResponse
    message.FunctionCallResponse(..) -> FunctionCallResponse
    message.NegotiateProtocolVersion(..) -> NegotiateProtocolVersion
    message.NoData -> NoData
    message.NoticeResponse(..) -> NoticeResponse
    message.NotificationResponse(..) -> NotificationResponse
    message.ParameterDescriptions(..) -> ParameterDescription
    message.ParameterStatus(..) -> ParameterStatus
    message.ParseComplete -> ParseComplete
    message.PortalSuspended -> PortalSuspended
    message.ReadyForQuery(..) -> ReadyForQuery
    message.RowDescription(..) -> RowDescription
  }
}

fn protocol_step(phase: Phase) -> ProtocolStep {
  case phase {
    query_step.AwaitingParseComplete -> error.AwaitingParseComplete
    query_step.AwaitingParameterDescription ->
      error.AwaitingParameterDescription
    query_step.AwaitingStatementColumns -> error.AwaitingStatementColumns
    query_step.AwaitingBindComplete -> error.AwaitingBindComplete
    query_step.AwaitingPortalColumns -> error.AwaitingPortalColumns
    query_step.ReadingExecuteRows -> error.ReadingExecuteRows
    query_step.AwaitingStatementResult -> error.AwaitingStatementResult
    ReadingSimpleQueryRows -> ReadingSqlRows
    query_step.ReadingCopyOut -> error.ReadingCopyOut
    query_step.AwaitingCopyComplete -> error.AwaitingCopyComplete
    query_step.AwaitingReadyForQuery -> error.AwaitingReadyForQuery
    query_step.AwaitingReadyForQueryAfterError ->
      error.AwaitingReadyForQueryAfterError
    query_step.AwaitingCloseComplete -> error.AwaitingCloseComplete
    query_step.CopyingIn -> error.CopyingIn
  }
}

fn pool_start_failure(start_error: actor.StartError) -> PoolStartFailure {
  case start_error {
    InitTimeout -> PoolStartTimedOut
    InitFailed(message) -> PoolInitFailed(message:)
    InitExited(exit_reason) ->
      PoolProcessExited(reason: format_exit_reason_text(exit_reason))
  }
}

fn format_exit_reason_text(exit_reason: ExitReason) -> String {
  case exit_reason {
    Normal -> "normal"
    Killed -> "killed"
    Abnormal(reason:) -> inspect(reason)
  }
}

fn listener_start_failure(
  start_error: actor.StartError,
) -> ListenerStartFailure {
  case start_error {
    InitTimeout -> ListenerStartTimedOut
    InitFailed(message) -> ListenerInitFailed(message:)
    InitExited(exit_reason) ->
      ListenerProcessExited(reason: format_exit_reason_text(exit_reason))
  }
}

fn create_transport_connect_failure(
  transport_error: TransportError,
  host: String,
  port: Int,
) -> ConnectFailure {
  case transport_error {
    ConnectRefused -> ConnectionRefused(host:, port:)
    transport.ConnectTimedOut -> error.ConnectTimedOut(host:, port:)
    DnsLookupFailed(host: unresolved) -> HostNotFound(host: unresolved)
    transport.TlsFailed(reason:) -> error.TlsFailed(tls_failure(reason))
    ServerRefusedTls -> error.TlsFailed(ServerHasNoTls)
    transport.TlsRequestAnsweredWithError ->
      error.TlsFailed(error.TlsRequestAnsweredWithError)
    transport.UnexpectedTlsAnswer(answer_byte:) ->
      error.TlsFailed(error.UnexpectedTlsAnswer(answer_byte:))
    BytesBeforeTls -> error.TlsFailed(BytesBeforeTlsHandshake)
    transport.ConnectClosed -> error.ConnectClosed(host:, port:)
    transport.ConnectReset -> error.ConnectReset(host:, port:)
    ConnectUnlisted(reason:) -> OsRefused(create_posix_error(reason))
  }
}

fn create_login_failure(
  login_error: LoginError(text),
  read_text: fn(text) -> String,
) -> ConnectFailure {
  case login_error {
    ServerRejectedLogin(report:) ->
      error.LoginRefused(create_server_error(report, read_text))
    UnexpectedMessage(message:) ->
      UnexpectedLoginMessage(server_message_kind(message))
    login.UnsupportedLoginMethod(method:) ->
      error.UnsupportedLoginMethod(name: format_login_method_name(method))
    login.PasswordRequired(method:) ->
      error.PasswordRequired(method: format_login_method_name(method))
    login.PasswordHasZeroByte -> error.PasswordHasZeroByte
    login.PasswordTooLong(length:) -> error.PasswordTooLong(length:)
    login.ChannelBindingNotOffered(method:) ->
      error.ChannelBindingNotOffered(method: format_login_method_name(method))
    login.ChannelBindingOfferedWithoutTls ->
      error.ChannelBindingOfferedWithoutTls
    login.CertificateHashFailed(error: certificate_error) ->
      error.CertificateHashFailed(certificate_fault(certificate_error))
    ScramServerFirstFailed(error: server_first_error) ->
      ScramFailed(server_first_fault(server_first_error))
    ScramServerFinalFailed(error: server_final_error) ->
      ScramFailed(server_final_fault(server_final_error))
    login.UnsupportedProtocolVersion(major_version:, minor_version:) ->
      error.UnsupportedProtocolVersion(major_version:, minor_version:)
  }
}

fn format_login_method_name(method: LoginMethod) -> String {
  case method {
    TrustLogin -> "trust"
    CleartextLogin -> "cleartext password"
    Md5Login -> "MD5"
    ScramLogin(mechanism:) -> mechanism
    SaslLogin(mechanisms:) -> "SASL (" <> join(mechanisms, ", ") <> ")"
    KerberosV5Login -> "Kerberos V5"
    GssLogin -> "GSSAPI"
    SspiLogin -> "SSPI"
  }
}

fn certificate_fault(certificate_error: CertificateError) -> CertificateFault {
  case certificate_error {
    channel_binding.InvalidCertificate -> error.InvalidCertificate
    channel_binding.UnsupportedSignatureAlgorithm(object_identifier:) ->
      error.UnsupportedSignatureAlgorithm(object_identifier:)
  }
}

fn server_first_fault(server_first_error: ServerFirstError) -> ScramFault {
  case server_first_error {
    scram.InvalidServerFirstMessage(message:) ->
      error.InvalidServerFirstMessage(message:)
    scram.MandatoryExtension(attribute:) -> error.MandatoryExtension(attribute:)
    scram.ServerNonceMismatch(server_nonce:) ->
      error.ServerNonceMismatch(server_nonce:)
    scram.ServerNonceTooLong(length:) -> error.ServerNonceTooLong(length:)
    scram.InvalidSalt(salt:) -> error.InvalidSalt(salt:)
    scram.InvalidIterationCount(iteration_count:) ->
      error.InvalidIterationCount(iteration_count:)
  }
}

fn server_final_fault(server_final_error: ServerFinalError) -> ScramFault {
  case server_final_error {
    scram.InvalidServerFinalMessage(message:) ->
      error.InvalidServerFinalMessage(message:)
    scram.ServerReportedError(error: scram_error_text) ->
      error.ServerReportedError(error: scram_error_text)
    scram.ServerSignatureMismatch -> error.ServerSignatureMismatch
  }
}

fn prepare_statement(sql, name, query_end, secrets, connection, endpoint) {
  use call_deadline <- try(get_next_call_deadline(query_end))
  prepare(statement(sql, name, secrets), call_deadline, connection)
  |> map_error(create_prepare_error_reason(_, endpoint, identity))
}

fn load_statement_type(sql, name, query_end, secrets, connection, endpoint) {
  use call_deadline <- try(get_next_call_deadline(query_end))
  load_current_type(statement(sql, name, secrets), call_deadline, connection)
  |> map_error(create_prepare_error_reason(_, endpoint, identity))
}

fn load_description(type_id, query_end, catalog, connection, endpoint) {
  use call_deadline <- try(get_next_call_deadline(query_end))
  catalog.describe(catalog, type_id, call_deadline, connection)
  |> map_error(create_catalog_error_reason(_, endpoint))
}

fn get_statement_result(outcome: Outcome(String)) {
  outcome.result
}

fn run_statement(
  sql,
  name,
  parameters,
  result_formats,
  query_end,
  secrets,
  connection,
  endpoint,
) {
  use call_deadline <- try(
    get_next_call_deadline(query_end) |> map_error(RunFailed),
  )
  run(
    statement(sql, name, secrets),
    parameters,
    result_formats,
    call_deadline,
    connection,
  )
  |> map(get_statement_result)
  |> map_error(run_failure(_, endpoint))
}

fn has_posix_name(code, name) -> Bool {
  get_name(code) == name
}
