//// The dream_errors value of each reason, and the accessors.

import dream_errors.{
  Conflict, Failed, Invalid, NotFound, Retry, Timeout, Unavailable,
}
import dream_postgres/error.{
  AmbiguousColumnName, AuthenticationCleartextPassword, AuthenticationGss,
  AuthenticationGssContinue, AuthenticationKerberosV5, AuthenticationMd5Password,
  AuthenticationOk, AuthenticationSasl, AuthenticationSaslContinue,
  AuthenticationSaslFinal, AuthenticationSspi, AuthorityFileEmpty,
  AuthorityFileUnreadable, AwaitingBindComplete, AwaitingCloseComplete,
  AwaitingCopyComplete, AwaitingParameterDescription, AwaitingParseComplete,
  AwaitingPortalColumns, AwaitingReadyForQuery, AwaitingReadyForQueryAfterError,
  AwaitingStatementColumns, AwaitingStatementResult, BackendKeyData,
  BindComplete, BytesAfterCopyTrailer, BytesBeforeTlsHandshake,
  CatalogProcessDown, CertificateExpired, CertificateHashFailed,
  CertificateHostMismatch, ChannelBindingNotOffered,
  ChannelBindingOfferedWithoutTls, ChannelBindingRequiresTls, ChannelTooLong,
  CircularDomain, CloseComplete, ClosedAfterDeadline, ClosedByServer,
  ColumnCountMismatch, ColumnReadTwice, ColumnTypeMismatch, CommandComplete,
  CommitRolledBack, ConnectClosed, ConnectFailed, ConnectReset, ConnectTimedOut,
  ConnectionBroke, ConnectionLost, ConnectionProcessDown, ConnectionRefused,
  CopyBothResponse, CopyData, CopyDone, CopyInResponse, CopyNeedsBinaryCodec,
  CopyNotRunning, CopyNotStarted, CopyOutResponse, CopyQueryHasParameters,
  CopyStatementRefused, CopyStreamCutShort, CopyingIn, DataRow, DebugSeverity,
  DecodeFailed, DuplicateParameter, EmptyParameterName, EmptyQueryResponse,
  EmptyUser, EncodeFailed, ErrorResponse, ErrorSeverity, FatalSeverity,
  FunctionCallResponse, HostNotFound, InfoSeverity, InterceptorFailed,
  InvalidCancelTimeout, InvalidCertificate, InvalidCheckoutTimeout,
  InvalidConfig, InvalidConnectTimeout, InvalidCopyFieldCount,
  InvalidCopyFieldLength, InvalidCopySignature, InvalidHealthCheckInterval,
  InvalidHost, InvalidIterationCount, InvalidMessageBody, InvalidMessageLength,
  InvalidPoolSize, InvalidPort, InvalidQueryTimeout, InvalidReconnectDelays,
  InvalidReportNumber, InvalidReturnRollbackTimeout, InvalidSalt,
  InvalidSecretKeyLength, InvalidServerFinalMessage, InvalidServerFirstMessage,
  InvalidSetupTimeout, InvalidStatementCacheLimit, InvalidUtf8,
  ListenerInitFailed, ListenerProcessExited, ListenerStartFailed,
  ListenerStartTimedOut, ListenerStopped, LogSeverity, LoginRefused,
  LoginSendFailed, MalformedCopyStream, MandatoryExtension, MessageTooLong,
  MissingPart, MissingReportField, MixedColumnReaders, NegotiateProtocolVersion,
  NoColumnAtPosition, NoColumnNamed, NoConnection, NoData, NoDatabaseToVerify,
  NoRows, NoticeResponse, NoticeSeverity, NotificationResponse, NumberOutOfRange,
  OptionsInNestedTransaction, OsError, OsRefused, PanicSeverity,
  ParameterCountMismatch, ParameterDescription, ParameterStatus,
  ParameterTypeMismatch, ParseComplete, PasswordHasZeroByte, PasswordRequired,
  PasswordTooLong, PoolHasNoDatabase, PoolInitFailed, PoolProcessExited,
  PoolStartFailed, PoolStartTimedOut, PoolStopped, PortalSuspended,
  PostgresError, ProtocolViolation, QueryTimeout, ReaderDependsOnValue,
  ReadingCopyOut, ReadingExecuteRows, ReadingSqlRows, ReadyForQuery,
  RecorderNotStarted, RecorderStopped, RecordingInUse, RecordingNotDecoded,
  RecordingNotFound, RecordingNotRead, RecordingNotWritten, RequestNotMatched,
  RequestNotRecorded, RequestNotWritable, Reset, RollbackAlsoFailed,
  RowDescription, ScramFailed, SecretColumnNotReplaced,
  SecretKeyLengthOutOfRange, SendTimedOut, Server, ServerError, ServerHasNoTls,
  ServerNonceMismatch, ServerNonceTooLong, ServerReportedError,
  ServerSignatureMismatch, SetupProcessExited, SetupTimedOut, SqlStatementFailed,
  StartupMessageTooLong, StatementChangedDuringRun, SubscriberHasNoProcess,
  TlsAlert, TlsAlertRaised, TlsFailed, TlsRequestAnsweredWithError, TooManyItems,
  TooManyRows, UndecodableLoginMessage, UndecodableServerMessage,
  UnexpectedCatalogAnswer, UnexpectedCommitAnswer, UnexpectedIdleMessage,
  UnexpectedListenAnswer, UnexpectedLoginMessage, UnexpectedNull,
  UnexpectedServerMessage, UnexpectedTlsAnswer, UnknownAuthenticationRequest,
  UnknownAuthority, UnknownFormatCode, UnknownMessageType,
  UnknownTransactionStatus, UnknownType, UnknownTypeKind, UnlistedSeverity,
  UnreadableCatalog, UnreadableRow, UnsupportedClientEncoding,
  UnsupportedCopyFlags, UnsupportedLoginMethod, UnsupportedProtocolVersion,
  UnsupportedSignatureAlgorithm, ValueOutOfRange, WarningSeverity,
  ZeroByteInParameter, ZeroByteInPassword, ZeroByteInString, format_error,
  get_column_name, get_constraint_name, get_server_error, get_sql_state,
  get_table_name, postgres_error_to_dream_error, report_to_server_error,
}
import dream_postgres/posix.{Eacces, Econnrefused, Ehostunreach}
import dream_postgres/raw.{Null, Text}
import dream_postgres/sql_state.{
  AdminShutdown, CheckViolation, DeadlockDetected, FeatureNotSupported,
  InsufficientPrivilege, InvalidPassword, InvalidTextRepresentation,
  LockNotAvailable, NotNullViolation, ObjectInUse, QueryCanceled,
  SerializationFailure, StatementCompletionUnknown, SuccessfulCompletion,
  TooManyConnections, UniqueViolation, Unlisted,
}
import dream_postgres/transaction.{create_rollback_failure}
import dream_test/matchers.{be_equal, be_none, be_some, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/postgres_failure.{with_reason, without_query}
import fixtures/server_error.{with_sql_state}
import fixtures/server_reports.{unique_violation}
import gleam/json.{UnexpectedEndOfInput}
import gleam/option.{None, Some}
import gleam/otp/actor.{InitTimeout}

pub fn tests() -> TestSuite {
  describe("error", [
    group("to_dream_error of each reason", [
      it("a host that is not found is Unavailable", fn() {
        // Arrange
        let failure = with_reason(ConnectFailed(HostNotFound("db.example")))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable("the host db.example was not found", failure))
        |> or_fail_with(
          "Expected Unavailable with the message: the host db.example was not found",
        )
      }),
      it("a refused connection is Unavailable", fn() {
        // Arrange
        let failure =
          with_reason(ConnectFailed(ConnectionRefused("localhost", 5432)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable(
          "localhost:5432 refused the connection",
          failure,
        ))
        |> or_fail_with(
          "Expected Unavailable with the message: localhost:5432 refused the connection",
        )
      }),
      it("a connect timeout is Unavailable", fn() {
        // Arrange
        let failure =
          with_reason(ConnectFailed(ConnectTimedOut("localhost", 5432)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable(
          "localhost:5432 did not answer in time",
          failure,
        ))
        |> or_fail_with(
          "Expected Unavailable with the message: localhost:5432 did not answer in time",
        )
      }),
      it("a server with no TLS is Unavailable", fn() {
        // Arrange
        let failure = with_reason(ConnectFailed(TlsFailed(ServerHasNoTls)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable(
          "the TLS handshake failed: the server does not offer TLS",
          failure,
        ))
        |> or_fail_with(
          "Expected Unavailable with the message: the TLS handshake failed: the server does not offer TLS",
        )
      }),
      it("an unknown authority is Unavailable", fn() {
        // Arrange
        let failure = with_reason(ConnectFailed(TlsFailed(UnknownAuthority)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable(
          "the TLS handshake failed: no trusted authority signed the certificate",
          failure,
        ))
        |> or_fail_with(
          "Expected Unavailable with the message: the TLS handshake failed: no trusted authority signed the certificate",
        )
      }),
      it("an expired certificate is Unavailable", fn() {
        // Arrange
        let failure = with_reason(ConnectFailed(TlsFailed(CertificateExpired)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable(
          "the TLS handshake failed: the certificate expired",
          failure,
        ))
        |> or_fail_with(
          "Expected Unavailable with the message: the TLS handshake failed: the certificate expired",
        )
      }),
      it("another TLS alert is Unavailable", fn() {
        // Arrange
        let failure =
          with_reason(ConnectFailed(TlsFailed(TlsAlert("bad record mac"))))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable(
          "the TLS handshake failed: bad record mac",
          failure,
        ))
        |> or_fail_with(
          "Expected Unavailable with the message: the TLS handshake failed: bad record mac",
        )
      }),
      it("a refused login is Unavailable", fn() {
        // Arrange
        let failure =
          with_reason(
            ConnectFailed(LoginRefused(with_sql_state(InvalidPassword, None))),
          )

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable(
          "the database refused the login: the message (28P01)",
          failure,
        ))
        |> or_fail_with(
          "Expected Unavailable with the message: the database refused the login: the message (28P01)",
        )
      }),
      it("an unsupported login method is Unavailable", fn() {
        // Arrange
        let failure = with_reason(ConnectFailed(UnsupportedLoginMethod("gss")))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable(
          "the server asks for the login method gss, which is not supported",
          failure,
        ))
        |> or_fail_with(
          "Expected Unavailable with the message: the server asks for the login method gss, which is not supported",
        )
      }),
      it("an OS error at connect is Unavailable", fn() {
        // Arrange
        let failure = with_reason(ConnectFailed(OsRefused(Econnrefused)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable(
          "the operating system refused the connection (econnrefused)",
          failure,
        ))
        |> or_fail_with(
          "Expected Unavailable with the message: the operating system refused the connection (econnrefused)",
        )
      }),
      it("a connection closed after a deadline is Unavailable", fn() {
        // Arrange
        let failure = with_reason(ConnectionLost(ClosedAfterDeadline))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable(
          "the connection was closed after a deadline passed, because the cancel of that query was not confirmed",
          failure,
        ))
        |> or_fail_with(
          "Expected Unavailable with the message about the close after a deadline",
        )
      }),
      it("a connection the server closed is Unavailable", fn() {
        // Arrange
        let failure = with_reason(ConnectionLost(ClosedByServer))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable("the database closed the connection", failure))
        |> or_fail_with(
          "Expected Unavailable with the message: the database closed the connection",
        )
      }),
      it("a reset connection is Unavailable", fn() {
        // Arrange
        let failure = with_reason(ConnectionLost(Reset))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable("the connection was reset", failure))
        |> or_fail_with(
          "Expected Unavailable with the message: the connection was reset",
        )
      }),
      it("an OS error on the socket is Unavailable", fn() {
        // Arrange
        let failure = with_reason(ConnectionLost(OsError(Ehostunreach)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable("the connection failed (ehostunreach)", failure))
        |> or_fail_with(
          "Expected Unavailable with the message: the connection failed (ehostunreach)",
        )
      }),
      it("no free connection is Unavailable", fn() {
        // Arrange
        let failure = with_reason(NoConnection)

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable(
          "no database connection was free in time",
          failure,
        ))
        |> or_fail_with(
          "Expected Unavailable with the message: no database connection was free in time",
        )
      }),
      it("a query timeout is Timeout", fn() {
        // Arrange
        let failure = with_reason(QueryTimeout(stopped_on_server: True))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Timeout("the query did not finish in time", failure))
        |> or_fail_with(
          "Expected Timeout with the message: the query did not finish in time",
        )
      }),
      it("a protocol violation is Failed", fn() {
        // Arrange
        let failure = with_reason(ProtocolViolation("unknown message type 33"))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the server broke the protocol: unknown message type 33",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the server broke the protocol: unknown message type 33",
        )
      }),
      it("a parameter count mismatch is Failed", fn() {
        // Arrange
        let failure = with_reason(ParameterCountMismatch(2, 1))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the query has 2 parameters, and 1 were given",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the query has 2 parameters, and 1 were given",
        )
      }),
      it("a parameter type mismatch is Failed", fn() {
        // Arrange
        let failure = with_reason(ParameterTypeMismatch(1, "int4", "text"))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "parameter $1 is int4, and the query gives it with the text codec",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: parameter $1 is int4, and the query gives it with the text codec",
        )
      }),
      it("a column count mismatch is Failed", fn() {
        // Arrange
        let failure = with_reason(ColumnCountMismatch(2, 3))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the row reader reads 2 columns, and the query returns 3",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the row reader reads 2 columns, and the query returns 3",
        )
      }),
      it("a column type mismatch is Failed", fn() {
        // Arrange
        let failure =
          with_reason(ColumnTypeMismatch(3, "published", "bool", "int"))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "column 3 (published) is bool, and the query reads it with the int codec",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: column 3 (published) is bool, and the query reads it with the int codec",
        )
      }),
      it("a column position out of range is Failed", fn() {
        // Arrange
        let failure = with_reason(NoColumnAtPosition(4, 3))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the row reader reads column 4, and the query returns 3 columns",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the row reader reads column 4, and the query returns 3 columns",
        )
      }),
      it("a missing column name is Failed", fn() {
        // Arrange
        let failure = with_reason(NoColumnNamed("title"))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed("the query returns no column named title", failure))
        |> or_fail_with(
          "Expected Failed with the message: the query returns no column named title",
        )
      }),
      it("an ambiguous column name is Failed", fn() {
        // Arrange
        let failure = with_reason(AmbiguousColumnName("id", 2))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "2 columns are named id, so the row reader cannot read it by name",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: 2 columns are named id, so the row reader cannot read it by name",
        )
      }),
      it("a column read twice is Failed", fn() {
        // Arrange
        let failure = with_reason(ColumnReadTwice(1, "id"))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the row reader reads column 1 (id) more than one time",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the row reader reads column 1 (id) more than one time",
        )
      }),
      it("mixed column readers are Failed", fn() {
        // Arrange
        let failure = with_reason(MixedColumnReaders)

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the row reader mixes column with column_at or column_named",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the row reader mixes column with column_at or column_named",
        )
      }),
      it("a statement that changes two times is Retry", fn() {
        // Arrange
        let failure = with_reason(StatementChangedDuringRun)

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Retry(
          "the statement changed during the run, because its tables or types changed",
          failure,
          None,
        ))
        |> or_fail_with(
          "Expected Retry with the message: the statement changed during the run, because its tables or types changed",
        )
      }),
      it("a reader that depends on a value is Failed", fn() {
        // Arrange
        let failure = with_reason(ReaderDependsOnValue(2))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "read 2 of the row reader chose its column or codec from a value it read",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: read 2 of the row reader chose its column or codec from a value it read",
        )
      }),
      it("a parameter that cannot be written is Invalid", fn() {
        // Arrange
        let failure = with_reason(EncodeFailed(2, "out of range for int2"))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Invalid(
          "parameter $2 could not be written: out of range for int2",
          failure,
        ))
        |> or_fail_with(
          "Expected Invalid with the message: parameter $2 could not be written: out of range for int2",
        )
      }),
      it("an unexpected NULL is Failed", fn() {
        // Arrange
        let failure = with_reason(UnexpectedNull(1, "total"))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "column 1 (total) is NULL, and the query reads it as not NULL",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: column 1 (total) is NULL, and the query reads it as not NULL",
        )
      }),
      it("a value out of range is Failed", fn() {
        // Arrange
        let failure = with_reason(ValueOutOfRange(2, "starts_at", "infinity"))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "column 2 (starts_at) holds infinity, which its codec cannot read",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: column 2 (starts_at) holds infinity, which its codec cannot read",
        )
      }),
      it("a value that cannot be read is Failed", fn() {
        // Arrange
        let failure = with_reason(DecodeFailed(1, "path", "not an ltree"))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "column 1 (path) could not be read: not an ltree",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: column 1 (path) could not be read: not an ltree",
        )
      }),
      it("too many rows is Failed", fn() {
        // Arrange
        let failure = with_reason(TooManyRows(2))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the query returned 2 rows, and at most 1 was expected",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the query returned 2 rows, and at most 1 was expected",
        )
      }),
      it("a commit that rolled back is Failed", fn() {
        // Arrange
        let failure = with_reason(CommitRolledBack(None))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the server rolled the transaction back at commit, because a statement in it failed",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the server rolled the transaction back at commit, because a statement in it failed",
        )
      }),
      it("a request with no recording is Failed", fn() {
        // Arrange
        let failure = with_reason(RequestNotRecorded("SELECT 1"))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the recording has no answer to the request: SELECT 1",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the recording has no answer to the request: SELECT 1",
        )
      }),
      it("a recording that could not be written is Failed", fn() {
        // Arrange
        let failure =
          with_reason(RecordingNotWritten("test/recordings/users.json", Eacces))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the recording test/recordings/users.json could not be written: eacces",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the recording test/recordings/users.json could not be written: eacces",
        )
      }),
      it("a stopped recorder is Unavailable", fn() {
        // Arrange
        let failure = with_reason(RecorderStopped)

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable("the recorder is stopped", failure))
        |> or_fail_with(
          "Expected Unavailable with the message: the recorder is stopped",
        )
      }),
      it("a request that is not the next recorded one is Failed", fn() {
        // Arrange
        let failure = with_reason(RequestNotMatched("SELECT 1", "SELECT 2"))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the request is not the next request of the recording: SELECT 2, the recording has: SELECT 1",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the request is not the next request of the recording: SELECT 2, the recording has: SELECT 1",
        )
      }),
      it("a missing recording is Failed", fn() {
        // Arrange
        let failure =
          with_reason(RecordingNotFound("test/recordings/users.json"))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the recording test/recordings/users.json does not exist",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the recording test/recordings/users.json does not exist",
        )
      }),
      it("a recording that could not be read is Failed", fn() {
        // Arrange
        let failure =
          with_reason(RecordingNotRead("test/recordings/users.json", Eacces))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the recording test/recordings/users.json could not be read: eacces",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the recording test/recordings/users.json could not be read: eacces",
        )
      }),
      it("a file that is not a recording is Failed", fn() {
        // Arrange
        let failure =
          with_reason(RecordingNotDecoded(
            "test/recordings/users.json",
            UnexpectedEndOfInput,
          ))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the file test/recordings/users.json is not a recording of this format",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the file test/recordings/users.json is not a recording of this format",
        )
      }),
      it("a recording that another recorder holds is Failed", fn() {
        // Arrange
        let failure = with_reason(RecordingInUse("test/recordings/users.json"))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "another recorder that runs holds the recording test/recordings/users.json",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: another recorder that runs holds the recording test/recordings/users.json",
        )
      }),
      it("a recorder process that did not start is Failed", fn() {
        // Arrange
        let failure = with_reason(RecorderNotStarted(InitTimeout))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed("the process of the recorder did not start", failure))
        |> or_fail_with(
          "Expected Failed with the message: the process of the recorder did not start",
        )
      }),
      it("a pool with no database is Failed", fn() {
        // Arrange
        let failure = with_reason(PoolHasNoDatabase)

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the pool has no database, so it holds no connection",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the pool has no database, so it holds no connection",
        )
      }),
      it("a secret column that could not be replaced is Failed", fn() {
        // Arrange
        let failure =
          with_reason(SecretColumnNotReplaced(
            "token",
            "the codec int does not take the type text",
          ))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the secret column token could not be replaced: the codec int does not take the type text",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the secret column token could not be replaced: the codec int does not take the type text",
        )
      }),
      it("an interceptor refusal is Failed", fn() {
        // Arrange
        let failure = with_reason(InterceptorFailed("read only"))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "an interceptor refused the query: read only",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: an interceptor refused the query: read only",
        )
      }),
    ]),
    group("to_dream_error of each server class", [
      it("a unique violation is Conflict", fn() {
        // Arrange
        let failure =
          with_reason(
            Server(with_sql_state(UniqueViolation, Some("users_email_key"))),
          )

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Conflict(
          "the message (23505, constraint users_email_key)",
          failure,
        ))
        |> or_fail_with(
          "Expected Conflict with the message: the message (23505, constraint users_email_key)",
        )
      }),
      it("a NOT NULL violation is Invalid", fn() {
        // Arrange
        let failure =
          with_reason(Server(with_sql_state(NotNullViolation, None)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Invalid("the message (23502)", failure))
        |> or_fail_with(
          "Expected Invalid with the message: the message (23502)",
        )
      }),
      it("a check violation is Invalid", fn() {
        // Arrange
        let failure =
          with_reason(
            Server(with_sql_state(CheckViolation, Some("price_positive"))),
          )

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Invalid(
          "the message (23514, constraint price_positive)",
          failure,
        ))
        |> or_fail_with(
          "Expected Invalid with the message: the message (23514, constraint price_positive)",
        )
      }),
      it("a deadlock is Retry", fn() {
        // Arrange
        let failure =
          with_reason(Server(with_sql_state(DeadlockDetected, None)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Retry("the message (40P01)", failure, None))
        |> or_fail_with("Expected Retry with the message: the message (40P01)")
      }),
      it("a serialization failure is Retry", fn() {
        // Arrange
        let failure =
          with_reason(Server(with_sql_state(SerializationFailure, None)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Retry("the message (40001)", failure, None))
        |> or_fail_with("Expected Retry with the message: the message (40001)")
      }),
      it("an unknown statement completion is Failed", fn() {
        // Arrange
        let failure =
          with_reason(Server(with_sql_state(StatementCompletionUnknown, None)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed("the message (40003)", failure))
        |> or_fail_with("Expected Failed with the message: the message (40003)")
      }),
      it("a cancelled query is Timeout", fn() {
        // Arrange
        let failure = with_reason(Server(with_sql_state(QueryCanceled, None)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Timeout("the message (57014)", failure))
        |> or_fail_with(
          "Expected Timeout with the message: the message (57014)",
        )
      }),
      it("another operator intervention is Unavailable", fn() {
        // Arrange
        let failure = with_reason(Server(with_sql_state(AdminShutdown, None)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable("the message (57P01)", failure))
        |> or_fail_with(
          "Expected Unavailable with the message: the message (57P01)",
        )
      }),
      it("a lock that is not free is Timeout", fn() {
        // Arrange
        let failure =
          with_reason(Server(with_sql_state(LockNotAvailable, None)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Timeout("the message (55P03)", failure))
        |> or_fail_with(
          "Expected Timeout with the message: the message (55P03)",
        )
      }),
      it("another object state error is Failed", fn() {
        // Arrange
        let failure = with_reason(Server(with_sql_state(ObjectInUse, None)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed("the message (55006)", failure))
        |> or_fail_with("Expected Failed with the message: the message (55006)")
      }),
      it("a data exception is Invalid", fn() {
        // Arrange
        let failure =
          with_reason(Server(with_sql_state(InvalidTextRepresentation, None)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Invalid("the message (22P02)", failure))
        |> or_fail_with(
          "Expected Invalid with the message: the message (22P02)",
        )
      }),
      it("too many connections is Unavailable", fn() {
        // Arrange
        let failure =
          with_reason(Server(with_sql_state(TooManyConnections, None)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable("the message (53300)", failure))
        |> or_fail_with(
          "Expected Unavailable with the message: the message (53300)",
        )
      }),
      it("a missing privilege is Failed", fn() {
        // Arrange
        let failure =
          with_reason(Server(with_sql_state(InsufficientPrivilege, None)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed("the message (42501)", failure))
        |> or_fail_with("Expected Failed with the message: the message (42501)")
      }),
      it("a feature that is not supported is Failed", fn() {
        // Arrange
        let failure =
          with_reason(Server(with_sql_state(FeatureNotSupported, None)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed("the message (0A000)", failure))
        |> or_fail_with("Expected Failed with the message: the message (0A000)")
      }),
      it("a successful completion code is Failed", fn() {
        // Arrange
        let failure =
          with_reason(Server(with_sql_state(SuccessfulCompletion, None)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed("the message (00000)", failure))
        |> or_fail_with("Expected Failed with the message: the message (00000)")
      }),
      it("a code of an unlisted class is Failed", fn() {
        // Arrange
        let failure =
          with_reason(Server(with_sql_state(Unlisted("99X99"), None)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed("the message (99X99)", failure))
        |> or_fail_with("Expected Failed with the message: the message (99X99)")
      }),
    ]),
    group("to_dream_error of each driver reason", [
      it("SQL that starts no COPY of the direction is Failed", fn() {
        // Arrange
        let failure = with_reason(CopyNotStarted(statement_ran: False))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the SQL did not start a COPY of the direction asked for",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the SQL did not start a COPY of the direction asked for",
        )
      }),
      it("a chunk for a COPY that ended is Failed", fn() {
        // Arrange
        let failure = with_reason(CopyNotRunning)

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed("the COPY does not run any more", failure))
        |> or_fail_with(
          "Expected Failed with the message: the COPY does not run any more",
        )
      }),
      it("SQL that ran to its end and starts no COPY is Failed", fn() {
        // Arrange
        let failure = with_reason(CopyNotStarted(statement_ran: True))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the SQL did not start a COPY of the direction asked for; the statement ran to its end, and outside a transaction it is committed",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the SQL did not start a COPY of the direction asked for; the statement ran to its end, and outside a transaction it is committed",
        )
      }),
      it(
        "a COPY statement after two statements of a `run_sql` call is Failed",
        fn() {
          // Arrange
          let failure = with_reason(CopyStatementRefused(statements_run: 2))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "a COPY statement cannot run as a query; the SQL ran 2 of its statements before it, and outside a transaction they are committed",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: a COPY statement cannot run as a query; the SQL ran 2 of its statements before it, and outside a transaction they are committed",
          )
        },
      ),
      it("a query timeout with no confirmed stop is Timeout", fn() {
        // Arrange
        let failure = with_reason(QueryTimeout(stopped_on_server: False))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Timeout(
          "the query did not finish in time, and the server did not confirm that it stopped",
          failure,
        ))
        |> or_fail_with(
          "Expected Timeout with the message: the query did not finish in time, and the server did not confirm that it stopped",
        )
      }),
      it(
        "a later statement of a `run_sql` call that failed is the kind of its server error",
        fn() {
          // Arrange
          let failure =
            with_reason(SqlStatementFailed(
              statements_run: 1,
              server_error: with_sql_state(
                UniqueViolation,
                Some("users_email_key"),
              ),
            ))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Conflict(
            "the SQL failed after it ran 1 of its statements (outside a transaction they are committed): the message (23505, constraint users_email_key)",
            failure,
          ))
          |> or_fail_with(
            "Expected Conflict with the message: the SQL failed after it ran 1 of its statements (outside a transaction they are committed): the message (23505, constraint users_email_key)",
          )
        },
      ),
      it("a COPY statement is Failed", fn() {
        // Arrange
        let failure = with_reason(CopyStatementRefused(statements_run: 0))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed("a COPY statement cannot run as a query", failure))
        |> or_fail_with(
          "Expected Failed with the message: a COPY statement cannot run as a query",
        )
      }),
      it("a request that cannot be written is Invalid", fn() {
        // Arrange
        let failure = with_reason(RequestNotWritable(ZeroByteInString("query")))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Invalid(
          "the request could not be written: the query holds a zero byte",
          failure,
        ))
        |> or_fail_with(
          "Expected Invalid with the message: the request could not be written: the query holds a zero byte",
        )
      }),
      it("a connection process that is down is Unavailable", fn() {
        // Arrange
        let failure = with_reason(ConnectionProcessDown)

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable("the connection process is gone", failure))
        |> or_fail_with(
          "Expected Unavailable with the message: the connection process is gone",
        )
      }),
      it("an unknown type is Failed", fn() {
        // Arrange
        let failure = with_reason(UnknownType(90_000))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed("the database has no type with OID 90000", failure))
        |> or_fail_with(
          "Expected Failed with the message: the database has no type with OID 90000",
        )
      }),
      it("an unreadable catalog is Failed", fn() {
        // Arrange
        let failure = with_reason(UnreadableCatalog(CircularDomain(90_000)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the type catalog could not be read: the base types of domain 90000 come back to a domain of the chain",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the type catalog could not be read: the base types of domain 90000 come back to a domain of the chain",
        )
      }),
      it("a catalog process that is down is Unavailable", fn() {
        // Arrange
        let failure = with_reason(CatalogProcessDown)

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable("the type catalog process is gone", failure))
        |> or_fail_with(
          "Expected Unavailable with the message: the type catalog process is gone",
        )
      }),
      it("an undecodable server message is Failed", fn() {
        // Arrange
        let failure =
          with_reason(UndecodableServerMessage(UnknownMessageType(33)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the server broke the protocol: unknown message type 33",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the server broke the protocol: unknown message type 33",
        )
      }),
      it("an unexpected server message is Failed", fn() {
        // Arrange
        let failure =
          with_reason(UnexpectedServerMessage(DataRow, AwaitingBindComplete))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the server broke the protocol: it sent DataRow while the client waited for BindComplete",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the server broke the protocol: it sent DataRow while the client waited for BindComplete",
        )
      }),
      it("an unexpected message between requests is Failed", fn() {
        // Arrange
        let failure = with_reason(UnexpectedIdleMessage(DataRow))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the server broke the protocol: it sent DataRow between requests",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the server broke the protocol: it sent DataRow between requests",
        )
      }),
    ]),
    group("each lost reason", [
      it(
        "the database read nothing within the send timeout, so the connection was closed",
        fn() {
          // Arrange
          let failure = with_reason(ConnectionLost(SendTimedOut))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the database read nothing within the send timeout, so the connection was closed",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: the database read nothing within the send timeout, so the connection was closed",
          )
        },
      ),
    ]),
    group("each TLS failure", [
      it(
        "the TLS handshake failed: the certificate does not name the host",
        fn() {
          // Arrange
          let failure =
            with_reason(ConnectFailed(TlsFailed(CertificateHostMismatch)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the TLS handshake failed: the certificate does not name the host",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: the TLS handshake failed: the certificate does not name the host",
          )
        },
      ),
      it(
        "the TLS handshake failed: the authority file ca.pem could not be read (enoent)",
        fn() {
          // Arrange
          let failure =
            with_reason(
              ConnectFailed(
                TlsFailed(AuthorityFileUnreadable("ca.pem", "enoent")),
              ),
            )

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the TLS handshake failed: the authority file ca.pem could not be read (enoent)",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: the TLS handshake failed: the authority file ca.pem could not be read (enoent)",
          )
        },
      ),
      it(
        "the TLS handshake failed: the authority file ca.pem holds no certificate",
        fn() {
          // Arrange
          let failure =
            with_reason(ConnectFailed(TlsFailed(AuthorityFileEmpty("ca.pem"))))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the TLS handshake failed: the authority file ca.pem holds no certificate",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: the TLS handshake failed: the authority file ca.pem holds no certificate",
          )
        },
      ),
      it(
        "the TLS handshake failed: the server answered the TLS request with an error",
        fn() {
          // Arrange
          let failure =
            with_reason(ConnectFailed(TlsFailed(TlsRequestAnsweredWithError)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the TLS handshake failed: the server answered the TLS request with an error",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: the TLS handshake failed: the server answered the TLS request with an error",
          )
        },
      ),
      it(
        "the TLS handshake failed: the server answered the TLS request with the byte 88",
        fn() {
          // Arrange
          let failure =
            with_reason(ConnectFailed(TlsFailed(UnexpectedTlsAnswer(88))))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the TLS handshake failed: the server answered the TLS request with the byte 88",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: the TLS handshake failed: the server answered the TLS request with the byte 88",
          )
        },
      ),
      it(
        "the TLS handshake failed: the server sent bytes before the TLS handshake",
        fn() {
          // Arrange
          let failure =
            with_reason(ConnectFailed(TlsFailed(BytesBeforeTlsHandshake)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the TLS handshake failed: the server sent bytes before the TLS handshake",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: the TLS handshake failed: the server sent bytes before the TLS handshake",
          )
        },
      ),
    ]),
    group("each request fault", [
      it("the request could not be written: the query holds a zero byte", fn() {
        // Arrange
        let failure = with_reason(RequestNotWritable(ZeroByteInString("query")))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Invalid(
          "the request could not be written: the query holds a zero byte",
          failure,
        ))
        |> or_fail_with(
          "Expected Invalid with the message: the request could not be written: the query holds a zero byte",
        )
      }),
      it(
        "the request could not be written: the parameters has 70000 items, and at most 65535 can be sent",
        fn() {
          // Arrange
          let failure =
            with_reason(RequestNotWritable(TooManyItems("parameters", 70_000)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Invalid(
            "the request could not be written: the parameters has 70000 items, and at most 65535 can be sent",
            failure,
          ))
          |> or_fail_with(
            "Expected Invalid with the message: the request could not be written: the parameters has 70000 items, and at most 65535 can be sent",
          )
        },
      ),
      it(
        "the request could not be written: the value -1 of the type OID is out of range",
        fn() {
          // Arrange
          let failure =
            with_reason(RequestNotWritable(NumberOutOfRange("type OID", -1)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Invalid(
            "the request could not be written: the value -1 of the type OID is out of range",
            failure,
          ))
          |> or_fail_with(
            "Expected Invalid with the message: the request could not be written: the value -1 of the type OID is out of range",
          )
        },
      ),
      it(
        "the request could not be written: the cancel key has 2 bytes, and it must have 4 to 256",
        fn() {
          // Arrange
          let failure =
            with_reason(RequestNotWritable(SecretKeyLengthOutOfRange(2)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Invalid(
            "the request could not be written: the cancel key has 2 bytes, and it must have 4 to 256",
            failure,
          ))
          |> or_fail_with(
            "Expected Invalid with the message: the request could not be written: the cancel key has 2 bytes, and it must have 4 to 256",
          )
        },
      ),
      it(
        "the request could not be written: a message of 5000000000 bytes is too long for its length field",
        fn() {
          // Arrange
          let failure =
            with_reason(RequestNotWritable(MessageTooLong(5_000_000_000)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Invalid(
            "the request could not be written: a message of 5000000000 bytes is too long for its length field",
            failure,
          ))
          |> or_fail_with(
            "Expected Invalid with the message: the request could not be written: a message of 5000000000 bytes is too long for its length field",
          )
        },
      ),
    ]),
    group("each catalog fault", [
      it(
        "the type catalog could not be read: a row of 2 values does not have the shape of a catalog row",
        fn() {
          // Arrange
          let failure =
            with_reason(UnreadableCatalog(UnreadableRow([Text(<<"x">>), Null])))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the type catalog could not be read: a row of 2 values does not have the shape of a catalog row",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the type catalog could not be read: a row of 2 values does not have the shape of a catalog row",
          )
        },
      ),
      it(
        "the type catalog could not be read: type 90000 has the unknown kind x",
        fn() {
          // Arrange
          let failure =
            with_reason(UnreadableCatalog(UnknownTypeKind(90_000, "x")))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the type catalog could not be read: type 90000 has the unknown kind x",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the type catalog could not be read: type 90000 has the unknown kind x",
          )
        },
      ),
      it(
        "the type catalog could not be read: type 90000 has the part 90001, which the catalog does not have",
        fn() {
          // Arrange
          let failure =
            with_reason(UnreadableCatalog(MissingPart(90_000, 90_001)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the type catalog could not be read: type 90000 has the part 90001, which the catalog does not have",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the type catalog could not be read: type 90000 has the part 90001, which the catalog does not have",
          )
        },
      ),
      it(
        "the type catalog could not be read: the base types of domain 90000 come back to a domain of the chain",
        fn() {
          // Arrange
          let failure = with_reason(UnreadableCatalog(CircularDomain(90_000)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the type catalog could not be read: the base types of domain 90000 come back to a domain of the chain",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the type catalog could not be read: the base types of domain 90000 come back to a domain of the chain",
          )
        },
      ),
    ]),
    group("each message fault", [
      it("the server broke the protocol: unknown message type 33", fn() {
        // Arrange
        let failure =
          with_reason(UndecodableServerMessage(UnknownMessageType(33)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the server broke the protocol: unknown message type 33",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the server broke the protocol: unknown message type 33",
        )
      }),
      it(
        "the server broke the protocol: message type 68 has the length 2, which is below 4",
        fn() {
          // Arrange
          let failure =
            with_reason(UndecodableServerMessage(InvalidMessageLength(68, 2)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: message type 68 has the length 2, which is below 4",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: message type 68 has the length 2, which is below 4",
          )
        },
      ),
      it(
        "the server broke the protocol: the body of message type 68 does not have its layout",
        fn() {
          // Arrange
          let failure =
            with_reason(UndecodableServerMessage(InvalidMessageBody(68)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: the body of message type 68 does not have its layout",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: the body of message type 68 does not have its layout",
          )
        },
      ),
      it(
        "the server broke the protocol: message type 84 holds text that is not UTF-8",
        fn() {
          // Arrange
          let failure = with_reason(UndecodableServerMessage(InvalidUtf8(84)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: message type 84 holds text that is not UTF-8",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: message type 84 holds text that is not UTF-8",
          )
        },
      ),
      it(
        "the server broke the protocol: unknown authentication request 99",
        fn() {
          // Arrange
          let failure =
            with_reason(
              UndecodableServerMessage(UnknownAuthenticationRequest(99)),
            )

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: unknown authentication request 99",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: unknown authentication request 99",
          )
        },
      ),
      it("the server broke the protocol: unknown transaction status 88", fn() {
        // Arrange
        let failure =
          with_reason(UndecodableServerMessage(UnknownTransactionStatus(88)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the server broke the protocol: unknown transaction status 88",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the server broke the protocol: unknown transaction status 88",
        )
      }),
      it(
        "the server broke the protocol: message type 84 has the unknown format code 2",
        fn() {
          // Arrange
          let failure =
            with_reason(UndecodableServerMessage(UnknownFormatCode(84, 2)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: message type 84 has the unknown format code 2",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: message type 84 has the unknown format code 2",
          )
        },
      ),
      it(
        "the server broke the protocol: the secret key has 2 bytes, and it must have 4 to 256",
        fn() {
          // Arrange
          let failure =
            with_reason(UndecodableServerMessage(InvalidSecretKeyLength(2)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: the secret key has 2 bytes, and it must have 4 to 256",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: the secret key has 2 bytes, and it must have 4 to 256",
          )
        },
      ),
      it("the server broke the protocol: message type 69 has no field 67", fn() {
        // Arrange
        let failure =
          with_reason(UndecodableServerMessage(MissingReportField(69, 67)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the server broke the protocol: message type 69 has no field 67",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the server broke the protocol: message type 69 has no field 67",
        )
      }),
      it(
        "the server broke the protocol: field 80 of message type 69 is not a number: x",
        fn() {
          // Arrange
          let failure =
            with_reason(
              UndecodableServerMessage(InvalidReportNumber(69, 80, "x")),
            )

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: field 80 of message type 69 is not a number: x",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: field 80 of message type 69 is not a number: x",
          )
        },
      ),
    ]),
    group("each server message kind", [
      it(
        "the server broke the protocol: it sent AuthenticationOk between requests",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedIdleMessage(AuthenticationOk))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent AuthenticationOk between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent AuthenticationOk between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent AuthenticationKerberosV5 between requests",
        fn() {
          // Arrange
          let failure =
            with_reason(UnexpectedIdleMessage(AuthenticationKerberosV5))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent AuthenticationKerberosV5 between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent AuthenticationKerberosV5 between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent AuthenticationCleartextPassword between requests",
        fn() {
          // Arrange
          let failure =
            with_reason(UnexpectedIdleMessage(AuthenticationCleartextPassword))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent AuthenticationCleartextPassword between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent AuthenticationCleartextPassword between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent AuthenticationMD5Password between requests",
        fn() {
          // Arrange
          let failure =
            with_reason(UnexpectedIdleMessage(AuthenticationMd5Password))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent AuthenticationMD5Password between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent AuthenticationMD5Password between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent AuthenticationGSS between requests",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedIdleMessage(AuthenticationGss))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent AuthenticationGSS between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent AuthenticationGSS between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent AuthenticationGSSContinue between requests",
        fn() {
          // Arrange
          let failure =
            with_reason(UnexpectedIdleMessage(AuthenticationGssContinue))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent AuthenticationGSSContinue between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent AuthenticationGSSContinue between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent AuthenticationSSPI between requests",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedIdleMessage(AuthenticationSspi))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent AuthenticationSSPI between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent AuthenticationSSPI between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent AuthenticationSASL between requests",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedIdleMessage(AuthenticationSasl))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent AuthenticationSASL between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent AuthenticationSASL between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent AuthenticationSASLContinue between requests",
        fn() {
          // Arrange
          let failure =
            with_reason(UnexpectedIdleMessage(AuthenticationSaslContinue))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent AuthenticationSASLContinue between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent AuthenticationSASLContinue between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent AuthenticationSASLFinal between requests",
        fn() {
          // Arrange
          let failure =
            with_reason(UnexpectedIdleMessage(AuthenticationSaslFinal))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent AuthenticationSASLFinal between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent AuthenticationSASLFinal between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent BackendKeyData between requests",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedIdleMessage(BackendKeyData))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent BackendKeyData between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent BackendKeyData between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent BindComplete between requests",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedIdleMessage(BindComplete))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent BindComplete between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent BindComplete between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent CloseComplete between requests",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedIdleMessage(CloseComplete))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent CloseComplete between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent CloseComplete between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent CommandComplete between requests",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedIdleMessage(CommandComplete))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent CommandComplete between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent CommandComplete between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent CopyData between requests",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedIdleMessage(CopyData))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent CopyData between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent CopyData between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent CopyDone between requests",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedIdleMessage(CopyDone))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent CopyDone between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent CopyDone between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent CopyInResponse between requests",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedIdleMessage(CopyInResponse))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent CopyInResponse between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent CopyInResponse between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent CopyOutResponse between requests",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedIdleMessage(CopyOutResponse))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent CopyOutResponse between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent CopyOutResponse between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent CopyBothResponse between requests",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedIdleMessage(CopyBothResponse))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent CopyBothResponse between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent CopyBothResponse between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent DataRow between requests",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedIdleMessage(DataRow))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent DataRow between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent DataRow between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent EmptyQueryResponse between requests",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedIdleMessage(EmptyQueryResponse))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent EmptyQueryResponse between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent EmptyQueryResponse between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent ErrorResponse between requests",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedIdleMessage(ErrorResponse))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent ErrorResponse between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent ErrorResponse between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent FunctionCallResponse between requests",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedIdleMessage(FunctionCallResponse))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent FunctionCallResponse between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent FunctionCallResponse between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent NegotiateProtocolVersion between requests",
        fn() {
          // Arrange
          let failure =
            with_reason(UnexpectedIdleMessage(NegotiateProtocolVersion))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent NegotiateProtocolVersion between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent NegotiateProtocolVersion between requests",
          )
        },
      ),
      it("the server broke the protocol: it sent NoData between requests", fn() {
        // Arrange
        let failure = with_reason(UnexpectedIdleMessage(NoData))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the server broke the protocol: it sent NoData between requests",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the server broke the protocol: it sent NoData between requests",
        )
      }),
      it(
        "the server broke the protocol: it sent NoticeResponse between requests",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedIdleMessage(NoticeResponse))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent NoticeResponse between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent NoticeResponse between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent NotificationResponse between requests",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedIdleMessage(NotificationResponse))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent NotificationResponse between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent NotificationResponse between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent ParameterDescription between requests",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedIdleMessage(ParameterDescription))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent ParameterDescription between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent ParameterDescription between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent ParameterStatus between requests",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedIdleMessage(ParameterStatus))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent ParameterStatus between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent ParameterStatus between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent ParseComplete between requests",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedIdleMessage(ParseComplete))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent ParseComplete between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent ParseComplete between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent PortalSuspended between requests",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedIdleMessage(PortalSuspended))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent PortalSuspended between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent PortalSuspended between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent ReadyForQuery between requests",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedIdleMessage(ReadyForQuery))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent ReadyForQuery between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent ReadyForQuery between requests",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent RowDescription between requests",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedIdleMessage(RowDescription))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent RowDescription between requests",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent RowDescription between requests",
          )
        },
      ),
    ]),
    group("each protocol step", [
      it(
        "the server broke the protocol: it sent NoData while the client waited for ParseComplete",
        fn() {
          // Arrange
          let failure =
            with_reason(UnexpectedServerMessage(NoData, AwaitingParseComplete))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent NoData while the client waited for ParseComplete",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent NoData while the client waited for ParseComplete",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent NoData while the client waited for ParameterDescription",
        fn() {
          // Arrange
          let failure =
            with_reason(UnexpectedServerMessage(
              NoData,
              AwaitingParameterDescription,
            ))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent NoData while the client waited for ParameterDescription",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent NoData while the client waited for ParameterDescription",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent NoData while the client waited for the columns of the statement",
        fn() {
          // Arrange
          let failure =
            with_reason(UnexpectedServerMessage(
              NoData,
              AwaitingStatementColumns,
            ))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent NoData while the client waited for the columns of the statement",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent NoData while the client waited for the columns of the statement",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent NoData while the client waited for BindComplete",
        fn() {
          // Arrange
          let failure =
            with_reason(UnexpectedServerMessage(NoData, AwaitingBindComplete))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent NoData while the client waited for BindComplete",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent NoData while the client waited for BindComplete",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent NoData while the client waited for the columns of the portal",
        fn() {
          // Arrange
          let failure =
            with_reason(UnexpectedServerMessage(NoData, AwaitingPortalColumns))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent NoData while the client waited for the columns of the portal",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent NoData while the client waited for the columns of the portal",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent NoData while the client waited for the rows of the run",
        fn() {
          // Arrange
          let failure =
            with_reason(UnexpectedServerMessage(NoData, ReadingExecuteRows))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent NoData while the client waited for the rows of the run",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent NoData while the client waited for the rows of the run",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent NoData while the client waited for the next result of the SQL",
        fn() {
          // Arrange
          let failure =
            with_reason(UnexpectedServerMessage(NoData, AwaitingStatementResult))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent NoData while the client waited for the next result of the SQL",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent NoData while the client waited for the next result of the SQL",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent NoData while the client waited for the rows of a statement of the SQL",
        fn() {
          // Arrange
          let failure =
            with_reason(UnexpectedServerMessage(NoData, ReadingSqlRows))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent NoData while the client waited for the rows of a statement of the SQL",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent NoData while the client waited for the rows of a statement of the SQL",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent NoData while the client waited for the data of a refused COPY",
        fn() {
          // Arrange
          let failure =
            with_reason(UnexpectedServerMessage(NoData, ReadingCopyOut))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent NoData while the client waited for the data of a refused COPY",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent NoData while the client waited for the data of a refused COPY",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent NoData while the client waited for the end of a refused COPY",
        fn() {
          // Arrange
          let failure =
            with_reason(UnexpectedServerMessage(NoData, AwaitingCopyComplete))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent NoData while the client waited for the end of a refused COPY",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent NoData while the client waited for the end of a refused COPY",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent NoData while the client waited for ReadyForQuery",
        fn() {
          // Arrange
          let failure =
            with_reason(UnexpectedServerMessage(NoData, AwaitingReadyForQuery))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent NoData while the client waited for ReadyForQuery",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent NoData while the client waited for ReadyForQuery",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent NoData while the client waited for ReadyForQuery after an error",
        fn() {
          // Arrange
          let failure =
            with_reason(UnexpectedServerMessage(
              NoData,
              AwaitingReadyForQueryAfterError,
            ))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent NoData while the client waited for ReadyForQuery after an error",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent NoData while the client waited for ReadyForQuery after an error",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent NoData while the client waited for CloseComplete",
        fn() {
          // Arrange
          let failure =
            with_reason(UnexpectedServerMessage(NoData, AwaitingCloseComplete))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent NoData while the client waited for CloseComplete",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent NoData while the client waited for CloseComplete",
          )
        },
      ),
      it(
        "the server broke the protocol: it sent NoData while the client waited for the end of a COPY FROM STDIN",
        fn() {
          // Arrange
          let failure = with_reason(UnexpectedServerMessage(NoData, CopyingIn))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the server broke the protocol: it sent NoData while the client waited for the end of a COPY FROM STDIN",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the server broke the protocol: it sent NoData while the client waited for the end of a COPY FROM STDIN",
          )
        },
      ),
    ]),
    group("each config fault", [
      it("the config is not valid: the host \"a b\" is not a valid host", fn() {
        // Arrange
        let failure = with_reason(InvalidConfig(InvalidHost("a b")))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Invalid(
          "the config is not valid: the host \"a b\" is not a valid host",
          failure,
        ))
        |> or_fail_with(
          "Expected Invalid with the message: the config is not valid: the host \"a b\" is not a valid host",
        )
      }),
      it("the config is not valid: the port 0 is not in 1 to 65535", fn() {
        // Arrange
        let failure = with_reason(InvalidConfig(InvalidPort(0)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Invalid(
          "the config is not valid: the port 0 is not in 1 to 65535",
          failure,
        ))
        |> or_fail_with(
          "Expected Invalid with the message: the config is not valid: the port 0 is not in 1 to 65535",
        )
      }),
      it("the config is not valid: the pool size 0 is below 1", fn() {
        // Arrange
        let failure = with_reason(InvalidConfig(InvalidPoolSize(0)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Invalid(
          "the config is not valid: the pool size 0 is below 1",
          failure,
        ))
        |> or_fail_with(
          "Expected Invalid with the message: the config is not valid: the pool size 0 is below 1",
        )
      }),
      it(
        "the config is not valid: the health check interval of 0 milliseconds is below 1",
        fn() {
          // Arrange
          let failure =
            with_reason(InvalidConfig(InvalidHealthCheckInterval(0)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Invalid(
            "the config is not valid: the health check interval of 0 milliseconds is below 1",
            failure,
          ))
          |> or_fail_with(
            "Expected Invalid with the message: the config is not valid: the health check interval of 0 milliseconds is below 1",
          )
        },
      ),
      it(
        "the config is not valid: the connect timeout of 0 milliseconds is below 1",
        fn() {
          // Arrange
          let failure = with_reason(InvalidConfig(InvalidConnectTimeout(0)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Invalid(
            "the config is not valid: the connect timeout of 0 milliseconds is below 1",
            failure,
          ))
          |> or_fail_with(
            "Expected Invalid with the message: the config is not valid: the connect timeout of 0 milliseconds is below 1",
          )
        },
      ),
      it(
        "the config is not valid: the setup timeout of 0 milliseconds is below 1",
        fn() {
          // Arrange
          let failure = with_reason(InvalidConfig(InvalidSetupTimeout(0)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Invalid(
            "the config is not valid: the setup timeout of 0 milliseconds is below 1",
            failure,
          ))
          |> or_fail_with(
            "Expected Invalid with the message: the config is not valid: the setup timeout of 0 milliseconds is below 1",
          )
        },
      ),
      it(
        "the config is not valid: the cancel timeout of 0 milliseconds is below 1",
        fn() {
          // Arrange
          let failure = with_reason(InvalidConfig(InvalidCancelTimeout(0)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Invalid(
            "the config is not valid: the cancel timeout of 0 milliseconds is below 1",
            failure,
          ))
          |> or_fail_with(
            "Expected Invalid with the message: the config is not valid: the cancel timeout of 0 milliseconds is below 1",
          )
        },
      ),
      it(
        "the config is not valid: the checkout timeout of 0 milliseconds is below 1",
        fn() {
          // Arrange
          let failure = with_reason(InvalidConfig(InvalidCheckoutTimeout(0)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Invalid(
            "the config is not valid: the checkout timeout of 0 milliseconds is below 1",
            failure,
          ))
          |> or_fail_with(
            "Expected Invalid with the message: the config is not valid: the checkout timeout of 0 milliseconds is below 1",
          )
        },
      ),
      it(
        "the config is not valid: the return rollback timeout of 0 milliseconds is below 1",
        fn() {
          // Arrange
          let failure =
            with_reason(InvalidConfig(InvalidReturnRollbackTimeout(0)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Invalid(
            "the config is not valid: the return rollback timeout of 0 milliseconds is below 1",
            failure,
          ))
          |> or_fail_with(
            "Expected Invalid with the message: the config is not valid: the return rollback timeout of 0 milliseconds is below 1",
          )
        },
      ),
      it(
        "the config is not valid: the query timeout of 0 milliseconds is below 1",
        fn() {
          // Arrange
          let failure = with_reason(InvalidConfig(InvalidQueryTimeout(0)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Invalid(
            "the config is not valid: the query timeout of 0 milliseconds is below 1",
            failure,
          ))
          |> or_fail_with(
            "Expected Invalid with the message: the config is not valid: the query timeout of 0 milliseconds is below 1",
          )
        },
      ),
      it(
        "the config is not valid: the reconnect delays are not valid: first 0 milliseconds, longest 10000 milliseconds",
        fn() {
          // Arrange
          let failure =
            with_reason(InvalidConfig(InvalidReconnectDelays(0, 10_000)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Invalid(
            "the config is not valid: the reconnect delays are not valid: first 0 milliseconds, longest 10000 milliseconds",
            failure,
          ))
          |> or_fail_with(
            "Expected Invalid with the message: the config is not valid: the reconnect delays are not valid: first 0 milliseconds, longest 10000 milliseconds",
          )
        },
      ),
      it(
        "the config is not valid: the statement cache limit 0 is below 1",
        fn() {
          // Arrange
          let failure =
            with_reason(InvalidConfig(InvalidStatementCacheLimit(0)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Invalid(
            "the config is not valid: the statement cache limit 0 is below 1",
            failure,
          ))
          |> or_fail_with(
            "Expected Invalid with the message: the config is not valid: the statement cache limit 0 is below 1",
          )
        },
      ),
      it("the config is not valid: the user is empty", fn() {
        // Arrange
        let failure = with_reason(InvalidConfig(EmptyUser))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Invalid(
          "the config is not valid: the user is empty",
          failure,
        ))
        |> or_fail_with(
          "Expected Invalid with the message: the config is not valid: the user is empty",
        )
      }),
      it("the config is not valid: the password holds a zero byte", fn() {
        // Arrange
        let failure = with_reason(InvalidConfig(ZeroByteInPassword))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Invalid(
          "the config is not valid: the password holds a zero byte",
          failure,
        ))
        |> or_fail_with(
          "Expected Invalid with the message: the config is not valid: the password holds a zero byte",
        )
      }),
      it(
        "the config is not valid: the startup parameter application_name holds a zero byte",
        fn() {
          // Arrange
          let failure =
            with_reason(InvalidConfig(ZeroByteInParameter("application_name")))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Invalid(
            "the config is not valid: the startup parameter application_name holds a zero byte",
            failure,
          ))
          |> or_fail_with(
            "Expected Invalid with the message: the config is not valid: the startup parameter application_name holds a zero byte",
          )
        },
      ),
      it("the config is not valid: a startup parameter has an empty name", fn() {
        // Arrange
        let failure = with_reason(InvalidConfig(EmptyParameterName))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Invalid(
          "the config is not valid: a startup parameter has an empty name",
          failure,
        ))
        |> or_fail_with(
          "Expected Invalid with the message: the config is not valid: a startup parameter has an empty name",
        )
      }),
      it(
        "the config is not valid: the startup parameter timezone is given more than one time",
        fn() {
          // Arrange
          let failure =
            with_reason(InvalidConfig(DuplicateParameter("timezone")))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Invalid(
            "the config is not valid: the startup parameter timezone is given more than one time",
            failure,
          ))
          |> or_fail_with(
            "Expected Invalid with the message: the config is not valid: the startup parameter timezone is given more than one time",
          )
        },
      ),
      it(
        "the config is not valid: the client encoding LATIN1 is not UTF-8, and dream_postgres reads and writes only UTF-8",
        fn() {
          // Arrange
          let failure =
            with_reason(InvalidConfig(UnsupportedClientEncoding("LATIN1")))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Invalid(
            "the config is not valid: the client encoding LATIN1 is not UTF-8, and dream_postgres reads and writes only UTF-8",
            failure,
          ))
          |> or_fail_with(
            "Expected Invalid with the message: the config is not valid: the client encoding LATIN1 is not UTF-8, and dream_postgres reads and writes only UTF-8",
          )
        },
      ),
    ]),
    group("each pool and transaction reason", [
      it("the pool did not start: the pool process did not start in time", fn() {
        // Arrange
        let failure = with_reason(PoolStartFailed(PoolStartTimedOut))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the pool did not start: the pool process did not start in time",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the pool did not start: the pool process did not start in time",
        )
      }),
      it(
        "the pool did not start: the pool process refused to start: no supervisor",
        fn() {
          // Arrange
          let failure =
            with_reason(PoolStartFailed(PoolInitFailed("no supervisor")))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the pool did not start: the pool process refused to start: no supervisor",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the pool did not start: the pool process refused to start: no supervisor",
          )
        },
      ),
      it(
        "the pool did not start: the pool process exited during its start: killed",
        fn() {
          // Arrange
          let failure =
            with_reason(PoolStartFailed(PoolProcessExited("killed")))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the pool did not start: the pool process exited during its start: killed",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the pool did not start: the pool process exited during its start: killed",
          )
        },
      ),
      it(
        "a transaction inside a transaction runs as a savepoint, so it cannot set an isolation level or read only",
        fn() {
          // Arrange
          let failure = with_reason(OptionsInNestedTransaction)

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "a transaction inside a transaction runs as a savepoint, so it cannot set an isolation level or read only",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: a transaction inside a transaction runs as a savepoint, so it cannot set an isolation level or read only",
          )
        },
      ),
      it(
        "a step error and a failed rollback are Unavailable with both messages",
        fn() {
          // Arrange
          let failure =
            with_reason(RollbackAlsoFailed(
              step_error: postgres_error_to_dream_error(with_reason(
                NoConnection,
              )),
              rollback_error: with_reason(PoolStopped),
            ))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the rollback after a failed step failed. The step: no database connection was free in time. The rollback: the pool is stopped",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message of the step and of the rollback",
          )
        },
      ),
      it("the server answered the commit with the tags [COMMIT, COMMIT]", fn() {
        // Arrange
        let failure = with_reason(UnexpectedCommitAnswer(["COMMIT", "COMMIT"]))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the server answered the commit with the tags [COMMIT, COMMIT]",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the server answered the commit with the tags [COMMIT, COMMIT]",
        )
      }),
      it("a field with a codec in the text format is Failed", fn() {
        // Arrange
        let failure = with_reason(CopyNeedsBinaryCodec(1, "id", "ltree"))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "column 1 (id) has the ltree codec in the text format, and a binary COPY needs a codec in the binary format",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: column 1 (id) has the ltree codec in the text format, and a binary COPY needs a codec in the binary format",
        )
      }),
      it("a COPY query with parameters is Failed", fn() {
        // Arrange
        let failure = with_reason(CopyQueryHasParameters(2))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the query has 2 parameters, and a COPY statement takes none",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the query has 2 parameters, and a COPY statement takes none",
        )
      }),
      it("COPY data with another signature is Failed", fn() {
        // Arrange
        let failure = with_reason(MalformedCopyStream(InvalidCopySignature))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the server broke the protocol: the COPY data does not start with the binary COPY signature",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the server broke the protocol: the COPY data does not start with the binary COPY signature",
        )
      }),
      it("COPY flags that the client cannot read are Failed", fn() {
        // Arrange
        let failure =
          with_reason(MalformedCopyStream(UnsupportedCopyFlags(65_536)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the server broke the protocol: the COPY header sets the flags 65536, which the client cannot read",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the server broke the protocol: the COPY header sets the flags 65536, which the client cannot read",
        )
      }),
      it("a COPY field count below -1 is Failed", fn() {
        // Arrange
        let failure =
          with_reason(MalformedCopyStream(InvalidCopyFieldCount(-2)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the server broke the protocol: a COPY tuple has the field count -2",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the server broke the protocol: a COPY tuple has the field count -2",
        )
      }),
      it("a COPY field length below -1 is Failed", fn() {
        // Arrange
        let failure =
          with_reason(MalformedCopyStream(InvalidCopyFieldLength(-2)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the server broke the protocol: a COPY field has the length -2",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the server broke the protocol: a COPY field has the length -2",
        )
      }),
      it("COPY data with no trailer is Failed", fn() {
        // Arrange
        let failure = with_reason(MalformedCopyStream(CopyStreamCutShort))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the server broke the protocol: the COPY data ended before its trailer",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the server broke the protocol: the COPY data ended before its trailer",
        )
      }),
      it("COPY data after the trailer is Failed", fn() {
        // Arrange
        let failure = with_reason(MalformedCopyStream(BytesAfterCopyTrailer))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the server broke the protocol: the COPY data has bytes after its trailer",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the server broke the protocol: the COPY data has bytes after its trailer",
        )
      }),
      it("the pool is stopped", fn() {
        // Arrange
        let failure = with_reason(PoolStopped)

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable("the pool is stopped", failure))
        |> or_fail_with(
          "Expected Unavailable with the message: the pool is stopped",
        )
      }),
      it("a connection with no database to verify is Failed", fn() {
        // Arrange
        let failure = with_reason(NoDatabaseToVerify)

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the connection has no database to check the queries against",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the connection has no database to check the queries against",
        )
      }),
      it("a channel name that is too long is Invalid", fn() {
        // Arrange
        let failure = with_reason(ChannelTooLong("jobs"))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Invalid(
          "the channel name jobs has more than 63 bytes",
          failure,
        ))
        |> or_fail_with(
          "Expected Invalid with the message: the channel name jobs has more than 63 bytes",
        )
      }),
      it("a subject with no process is Invalid", fn() {
        // Arrange
        let failure = with_reason(SubscriberHasNoProcess)

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Invalid(
          "the subject of the subscription has no process",
          failure,
        ))
        |> or_fail_with(
          "Expected Invalid with the message: the subject of the subscription has no process",
        )
      }),
      it("an unexpected answer to LISTEN is Failed", fn() {
        // Arrange
        let failure = with_reason(UnexpectedListenAnswer)

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the server broke the protocol: it answered LISTEN with an error after a result, or with a COPY",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the server broke the protocol: it answered LISTEN with an error after a result, or with a COPY",
        )
      }),
      it("the listener is stopped", fn() {
        // Arrange
        let failure = with_reason(ListenerStopped)

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable("the listener is stopped", failure))
        |> or_fail_with(
          "Expected Unavailable with the message: the listener is stopped",
        )
      }),
      it("a listener that did not start in time is Failed", fn() {
        // Arrange
        let failure = with_reason(ListenerStartFailed(ListenerStartTimedOut))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the listener did not start: the listener process did not start in time",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the listener did not start: the listener process did not start in time",
        )
      }),
      it("a listener that refused to start is Failed", fn() {
        // Arrange
        let failure = with_reason(ListenerStartFailed(ListenerInitFailed("no")))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the listener did not start: the listener process refused to start: no",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the listener did not start: the listener process refused to start: no",
        )
      }),
      it("a listener that exited during its start is Failed", fn() {
        // Arrange
        let failure =
          with_reason(ListenerStartFailed(ListenerProcessExited("killed")))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Failed(
          "the listener did not start: the listener process exited during its start: killed",
          failure,
        ))
        |> or_fail_with(
          "Expected Failed with the message: the listener did not start: the listener process exited during its start: killed",
        )
      }),
    ]),
    group("each connect failure of a login", [
      it(
        "the password has 5000 bytes, which is too long to send as a cleartext password",
        fn() {
          // Arrange
          let failure = with_reason(ConnectFailed(PasswordTooLong(5000)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the password has 5000 bytes, which is too long to send as a cleartext password",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: the password has 5000 bytes, which is too long to send as a cleartext password",
          )
        },
      ),
      it(
        "the SCRAM login failed: the nonce of the server has 5000 bytes, which is too long for the SCRAM exchange",
        fn() {
          // Arrange
          let failure =
            with_reason(ConnectFailed(ScramFailed(ServerNonceTooLong(5000))))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the SCRAM login failed: the nonce of the server has 5000 bytes, which is too long for the SCRAM exchange",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: the SCRAM login failed: the nonce of the server has 5000 bytes, which is too long for the SCRAM exchange",
          )
        },
      ),
      it(
        "the config is not valid: the startup message has 2147483648 bytes, which is too long for its length field",
        fn() {
          // Arrange
          let failure =
            with_reason(InvalidConfig(StartupMessageTooLong(2_147_483_648)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Invalid(
            "the config is not valid: the startup message has 2147483648 bytes, which is too long for its length field",
            failure,
          ))
          |> or_fail_with(
            "Expected Invalid with the message: the config is not valid: the startup message has 2147483648 bytes, which is too long for its length field",
          )
        },
      ),
      it(
        "the type catalog could not be read: the server answered the catalog query with a COPY or with an error after a result",
        fn() {
          // Arrange
          let failure = with_reason(UnreadableCatalog(UnexpectedCatalogAnswer))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Failed(
            "the type catalog could not be read: the server answered the catalog query with a COPY or with an error after a result",
            failure,
          ))
          |> or_fail_with(
            "Expected Failed with the message: the type catalog could not be read: the server answered the catalog query with a COPY or with an error after a result",
          )
        },
      ),
      it("db:5432 closed the connection during the connect", fn() {
        // Arrange
        let failure = with_reason(ConnectFailed(ConnectClosed("db", 5432)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable(
          "db:5432 closed the connection during the connect",
          failure,
        ))
        |> or_fail_with(
          "Expected Unavailable with the message: db:5432 closed the connection during the connect",
        )
      }),
      it("the connection to db:5432 was reset during the connect", fn() {
        // Arrange
        let failure = with_reason(ConnectFailed(ConnectReset("db", 5432)))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable(
          "the connection to db:5432 was reset during the connect",
          failure,
        ))
        |> or_fail_with(
          "Expected Unavailable with the message: the connection to db:5432 was reset during the connect",
        )
      }),
      it(
        "a login message could not be sent: the database read nothing within the send timeout, so the connection was closed",
        fn() {
          // Arrange
          let failure =
            with_reason(ConnectFailed(LoginSendFailed(SendTimedOut)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "a login message could not be sent: the database read nothing within the send timeout, so the connection was closed",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: a login message could not be sent: the database read nothing within the send timeout, so the connection was closed",
          )
        },
      ),
      it("the TLS layer raised the alert bad_record_mac", fn() {
        // Arrange
        let failure =
          with_reason(ConnectionLost(TlsAlertRaised("bad_record_mac")))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable(
          "the TLS layer raised the alert bad_record_mac",
          failure,
        ))
        |> or_fail_with(
          "Expected Unavailable with the message: the TLS layer raised the alert bad_record_mac",
        )
      }),
      it(
        "the connection broke during the login: the connection was reset",
        fn() {
          // Arrange
          let failure = with_reason(ConnectFailed(ConnectionBroke(Reset)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the connection broke during the login: the connection was reset",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: the connection broke during the login: the connection was reset",
          )
        },
      ),
      it(
        "the server asks for a password with the login method MD5, and the config has none",
        fn() {
          // Arrange
          let failure = with_reason(ConnectFailed(PasswordRequired("MD5")))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the server asks for a password with the login method MD5, and the config has none",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: the server asks for a password with the login method MD5, and the config has none",
          )
        },
      ),
      it(
        "the server sent DataRow at a step of the login that does not allow it",
        fn() {
          // Arrange
          let failure =
            with_reason(ConnectFailed(UnexpectedLoginMessage(DataRow)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the server sent DataRow at a step of the login that does not allow it",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: the server sent DataRow at a step of the login that does not allow it",
          )
        },
      ),
      it(
        "the server broke the protocol during the login: unknown message type 1",
        fn() {
          // Arrange
          let failure =
            with_reason(
              ConnectFailed(UndecodableLoginMessage(UnknownMessageType(1))),
            )

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the server broke the protocol during the login: unknown message type 1",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: the server broke the protocol during the login: unknown message type 1",
          )
        },
      ),
      it("the connect and the login did not finish in time", fn() {
        // Arrange
        let failure = with_reason(ConnectFailed(SetupTimedOut))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable(
          "the connect and the login did not finish in time",
          failure,
        ))
        |> or_fail_with(
          "Expected Unavailable with the message: the connect and the login did not finish in time",
        )
      }),
      it("the connection process exited while it connected", fn() {
        // Arrange
        let failure = with_reason(ConnectFailed(SetupProcessExited))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable(
          "the connection process exited while it connected",
          failure,
        ))
        |> or_fail_with(
          "Expected Unavailable with the message: the connection process exited while it connected",
        )
      }),
      it(
        "the login settings are not valid: the password holds a zero byte",
        fn() {
          // Arrange
          let failure = with_reason(ConnectFailed(PasswordHasZeroByte))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the login settings are not valid: the password holds a zero byte",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: the login settings are not valid: the password holds a zero byte",
          )
        },
      ),
      it(
        "the login requires channel binding, and the connection has no TLS",
        fn() {
          // Arrange
          let failure = with_reason(ConnectFailed(ChannelBindingRequiresTls))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the login requires channel binding, and the connection has no TLS",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: the login requires channel binding, and the connection has no TLS",
          )
        },
      ),
      it(
        "the login requires channel binding, and the server asks for MD5",
        fn() {
          // Arrange
          let failure =
            with_reason(ConnectFailed(ChannelBindingNotOffered("MD5")))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the login requires channel binding, and the server asks for MD5",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: the login requires channel binding, and the server asks for MD5",
          )
        },
      ),
      it("the server offers channel binding on a connection with no TLS", fn() {
        // Arrange
        let failure =
          with_reason(ConnectFailed(ChannelBindingOfferedWithoutTls))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable(
          "the server offers channel binding on a connection with no TLS",
          failure,
        ))
        |> or_fail_with(
          "Expected Unavailable with the message: the server offers channel binding on a connection with no TLS",
        )
      }),
      it(
        "the server answers with the protocol version 3.9, which the client does not speak",
        fn() {
          // Arrange
          let failure =
            with_reason(ConnectFailed(UnsupportedProtocolVersion(3, 9)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the server answers with the protocol version 3.9, which the client does not speak",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: the server answers with the protocol version 3.9, which the client does not speak",
          )
        },
      ),
    ]),
    group("each certificate fault", [
      it(
        "the certificate of the server gives no channel binding data: the certificate is not a DER X.509 certificate",
        fn() {
          // Arrange
          let failure =
            with_reason(
              ConnectFailed(CertificateHashFailed(InvalidCertificate)),
            )

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the certificate of the server gives no channel binding data: the certificate is not a DER X.509 certificate",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: the certificate of the server gives no channel binding data: the certificate is not a DER X.509 certificate",
          )
        },
      ),
      it(
        "the certificate of the server gives no channel binding data: the signature algorithm 1.3.101.112 names no hash that channel binding can use",
        fn() {
          // Arrange
          let failure =
            with_reason(
              ConnectFailed(
                CertificateHashFailed(
                  UnsupportedSignatureAlgorithm([1, 3, 101, 112]),
                ),
              ),
            )

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the certificate of the server gives no channel binding data: the signature algorithm 1.3.101.112 names no hash that channel binding can use",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: the certificate of the server gives no channel binding data: the signature algorithm 1.3.101.112 names no hash that channel binding can use",
          )
        },
      ),
    ]),
    group("each SCRAM fault", [
      it(
        "the SCRAM login failed: the server-first-message does not have the form of RFC 5802",
        fn() {
          // Arrange
          let failure =
            with_reason(
              ConnectFailed(ScramFailed(InvalidServerFirstMessage(<<"x">>))),
            )

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the SCRAM login failed: the server-first-message does not have the form of RFC 5802",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: the SCRAM login failed: the server-first-message does not have the form of RFC 5802",
          )
        },
      ),
      it(
        "the SCRAM login failed: the server-first-message has the mandatory extension m=ext",
        fn() {
          // Arrange
          let failure =
            with_reason(ConnectFailed(ScramFailed(MandatoryExtension("m=ext"))))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the SCRAM login failed: the server-first-message has the mandatory extension m=ext",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: the SCRAM login failed: the server-first-message has the mandatory extension m=ext",
          )
        },
      ),
      it(
        "the SCRAM login failed: the nonce of the server does not extend the nonce of the client",
        fn() {
          // Arrange
          let failure =
            with_reason(ConnectFailed(ScramFailed(ServerNonceMismatch("abc"))))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the SCRAM login failed: the nonce of the server does not extend the nonce of the client",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: the SCRAM login failed: the nonce of the server does not extend the nonce of the client",
          )
        },
      ),
      it("the SCRAM login failed: the salt is not base64", fn() {
        // Arrange
        let failure = with_reason(ConnectFailed(ScramFailed(InvalidSalt("!"))))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable(
          "the SCRAM login failed: the salt is not base64",
          failure,
        ))
        |> or_fail_with(
          "Expected Unavailable with the message: the SCRAM login failed: the salt is not base64",
        )
      }),
      it("the SCRAM login failed: the iteration count 0 is not 1 or more", fn() {
        // Arrange
        let failure =
          with_reason(ConnectFailed(ScramFailed(InvalidIterationCount("0"))))

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Unavailable(
          "the SCRAM login failed: the iteration count 0 is not 1 or more",
          failure,
        ))
        |> or_fail_with(
          "Expected Unavailable with the message: the SCRAM login failed: the iteration count 0 is not 1 or more",
        )
      }),
      it(
        "the SCRAM login failed: the server-final-message does not have the form of RFC 5802",
        fn() {
          // Arrange
          let failure =
            with_reason(
              ConnectFailed(ScramFailed(InvalidServerFinalMessage(<<"x">>))),
            )

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the SCRAM login failed: the server-final-message does not have the form of RFC 5802",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: the SCRAM login failed: the server-final-message does not have the form of RFC 5802",
          )
        },
      ),
      it(
        "the SCRAM login failed: the server ended the exchange with the error invalid-proof",
        fn() {
          // Arrange
          let failure =
            with_reason(
              ConnectFailed(ScramFailed(ServerReportedError("invalid-proof"))),
            )

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the SCRAM login failed: the server ended the exchange with the error invalid-proof",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: the SCRAM login failed: the server ended the exchange with the error invalid-proof",
          )
        },
      ),
      it(
        "the SCRAM login failed: the signature of the server is wrong, so the server does not know the password",
        fn() {
          // Arrange
          let failure =
            with_reason(ConnectFailed(ScramFailed(ServerSignatureMismatch)))

          // Act
          let found = postgres_error_to_dream_error(failure)

          // Assert
          found
          |> should
          |> be_equal(Unavailable(
            "the SCRAM login failed: the signature of the server is wrong, so the server does not know the password",
            failure,
          ))
          |> or_fail_with(
            "Expected Unavailable with the message: the SCRAM login failed: the signature of the server is wrong, so the server does not know the password",
          )
        },
      ),
    ]),
    group("the query name", [
      it("puts the query name in front of the message", fn() {
        // Arrange
        let failure =
          PostgresError(
            query_name: Some("user.create"),
            sql: Some("insert into users"),
            reason: Server(with_sql_state(
              UniqueViolation,
              Some("users_email_key"),
            )),
          )

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(Conflict(
          "user.create: the message (23505, constraint users_email_key)",
          failure,
        ))
        |> or_fail_with(
          "Expected the query name user.create in front of the message",
        )
      }),
    ]),
    group("no_rows", [
      it("is a missing thing that keeps the query as its cause", fn() {
        // Arrange
        let failure =
          PostgresError(
            query_name: Some("user.find"),
            sql: Some("select 1"),
            reason: NoRows,
          )

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(NotFound("user.find: the query returned no row", failure))
        |> or_fail_with("Expected NotFound with the name user.find in front")
      }),
      it("is NotFound with no name", fn() {
        // Arrange
        let failure = with_reason(NoRows)

        // Act
        let found = postgres_error_to_dream_error(failure)

        // Assert
        found
        |> should
        |> be_equal(NotFound("the query returned no row", failure))
        |> or_fail_with("Expected NotFound with no name in front")
      }),
    ]),
    group("server_error_from_report", [
      it("keeps every field of the report", fn() {
        // Arrange
        let report = unique_violation("ERROR")

        // Act
        let found = report_to_server_error(report)

        // Assert
        found
        |> should
        |> be_equal(
          ServerError(
            severity: ErrorSeverity,
            sql_state: UniqueViolation,
            message: "duplicate key value violates unique constraint",
            detail: Some("Key (email)=(a@b) already exists."),
            hint: Some("a hint"),
            position: Some(8),
            internal_position: Some(3),
            internal_query: Some("select 1"),
            context: Some("SQL function"),
            schema: Some("public"),
            table: Some("users"),
            column: Some("email"),
            data_type: Some("text"),
            constraint: Some("users_email_key"),
            file: Some("nbtinsert.c"),
            line: Some(666),
            routine: Some("_bt_check_unique"),
            localized_severity: "FEHLER",
            other_fields: [#(90, "a field of a newer server")],
          ),
        )
        |> or_fail_with(
          "Expected every field of the report in the server error",
        )
      }),
      it("reads the severity ERROR", fn() {
        // Arrange
        let report = unique_violation("ERROR")

        // Act
        let found = report_to_server_error(report)

        // Assert
        found.severity
        |> should
        |> be_equal(ErrorSeverity)
        |> or_fail_with("Expected ErrorSeverity for the severity ERROR")
      }),
      it("reads the severity FATAL", fn() {
        // Arrange
        let report = unique_violation("FATAL")

        // Act
        let found = report_to_server_error(report)

        // Assert
        found.severity
        |> should
        |> be_equal(FatalSeverity)
        |> or_fail_with("Expected FatalSeverity for the severity FATAL")
      }),
      it("reads the severity PANIC", fn() {
        // Arrange
        let report = unique_violation("PANIC")

        // Act
        let found = report_to_server_error(report)

        // Assert
        found.severity
        |> should
        |> be_equal(PanicSeverity)
        |> or_fail_with("Expected PanicSeverity for the severity PANIC")
      }),
      it("reads the severity WARNING", fn() {
        // Arrange
        let report = unique_violation("WARNING")

        // Act
        let found = report_to_server_error(report)

        // Assert
        found.severity
        |> should
        |> be_equal(WarningSeverity)
        |> or_fail_with("Expected WarningSeverity for the severity WARNING")
      }),
      it("reads the severity NOTICE", fn() {
        // Arrange
        let report = unique_violation("NOTICE")

        // Act
        let found = report_to_server_error(report)

        // Assert
        found.severity
        |> should
        |> be_equal(NoticeSeverity)
        |> or_fail_with("Expected NoticeSeverity for the severity NOTICE")
      }),
      it("reads the severity DEBUG", fn() {
        // Arrange
        let report = unique_violation("DEBUG")

        // Act
        let found = report_to_server_error(report)

        // Assert
        found.severity
        |> should
        |> be_equal(DebugSeverity)
        |> or_fail_with("Expected DebugSeverity for the severity DEBUG")
      }),
      it("reads the severity INFO", fn() {
        // Arrange
        let report = unique_violation("INFO")

        // Act
        let found = report_to_server_error(report)

        // Assert
        found.severity
        |> should
        |> be_equal(InfoSeverity)
        |> or_fail_with("Expected InfoSeverity for the severity INFO")
      }),
      it("reads the severity LOG", fn() {
        // Arrange
        let report = unique_violation("LOG")

        // Act
        let found = report_to_server_error(report)

        // Assert
        found.severity
        |> should
        |> be_equal(LogSeverity)
        |> or_fail_with("Expected LogSeverity for the severity LOG")
      }),
      it("reads the severity SHOUT", fn() {
        // Arrange
        let report = unique_violation("SHOUT")

        // Act
        let found = report_to_server_error(report)

        // Assert
        found.severity
        |> should
        |> be_equal(UnlistedSeverity("SHOUT"))
        |> or_fail_with(
          "Expected UnlistedSeverity(\"SHOUT\") for the severity SHOUT",
        )
      }),
    ]),
    group("accessors", [
      it("reads the server error of a server failure", fn() {
        // Arrange
        let failure =
          postgres_error_to_dream_error(
            with_reason(
              Server(with_sql_state(UniqueViolation, Some("users_email_key"))),
            ),
          )

        // Act
        let found = get_server_error(failure)

        // Assert
        found
        |> should
        |> be_some()
        |> be_equal(with_sql_state(UniqueViolation, Some("users_email_key")))
        |> or_fail_with("Expected the unique violation of the server failure")
      }),
      it("reads the server error of a refused login", fn() {
        // Arrange
        let failure =
          postgres_error_to_dream_error(
            with_reason(
              ConnectFailed(
                LoginRefused(with_sql_state(
                  UniqueViolation,
                  Some("users_email_key"),
                )),
              ),
            ),
          )

        // Act
        let found = get_server_error(failure)

        // Assert
        found
        |> should
        |> be_some()
        |> be_equal(with_sql_state(UniqueViolation, Some("users_email_key")))
        |> or_fail_with("Expected the unique violation of the refused login")
      }),
      it("reads the server error of the step of a failed rollback", fn() {
        // Arrange
        let step_error =
          postgres_error_to_dream_error(
            with_reason(
              Server(with_sql_state(UniqueViolation, Some("users_email_key"))),
            ),
          )
        let failure =
          postgres_error_to_dream_error(create_rollback_failure(
            step_error,
            with_reason(PoolStopped),
          ))

        // Act
        let found = get_server_error(failure)

        // Assert
        found
        |> should
        |> be_some()
        |> be_equal(with_sql_state(UniqueViolation, Some("users_email_key")))
        |> or_fail_with("Expected the unique violation of the failed step")
      }),
      it("reads the server error of a commit that rolled back", fn() {
        // Arrange
        let failure =
          postgres_error_to_dream_error(
            with_reason(
              CommitRolledBack(
                Some(with_sql_state(UniqueViolation, Some("users_email_key"))),
              ),
            ),
          )

        // Act
        let found = get_server_error(failure)

        // Assert
        found
        |> should
        |> be_some()
        |> be_equal(with_sql_state(UniqueViolation, Some("users_email_key")))
        |> or_fail_with(
          "Expected the unique violation of the commit that rolled back",
        )
      }),
      it("has the server error of a later statement of a `run_sql` call", fn() {
        // Arrange
        let failure =
          postgres_error_to_dream_error(
            with_reason(SqlStatementFailed(
              statements_run: 1,
              server_error: with_sql_state(
                UniqueViolation,
                Some("users_email_key"),
              ),
            )),
          )

        // Act
        let found = get_server_error(failure)

        // Assert
        found
        |> should
        |> be_some()
        |> be_equal(with_sql_state(UniqueViolation, Some("users_email_key")))
        |> or_fail_with(
          "Expected the unique violation of the `run_sql` call statement",
        )
      }),
      it("has no server error for a timeout", fn() {
        // Arrange
        let failure =
          postgres_error_to_dream_error(
            with_reason(QueryTimeout(stopped_on_server: True)),
          )

        // Act
        let found = get_server_error(failure)

        // Assert
        found
        |> should
        |> be_none()
        |> or_fail_with("Expected no server error for a query timeout")
      }),
      it("has no server error for NotFound", fn() {
        // Arrange
        let failure = without_query(NoRows)

        // Act
        let found = get_server_error(failure)

        // Assert
        found
        |> should
        |> be_none()
        |> or_fail_with("Expected no server error for NotFound")
      }),
      it("reads the SQLSTATE", fn() {
        // Arrange
        let failure =
          postgres_error_to_dream_error(
            with_reason(
              Server(with_sql_state(UniqueViolation, Some("users_email_key"))),
            ),
          )

        // Act
        let found = get_sql_state(failure)

        // Assert
        found
        |> should
        |> be_some()
        |> be_equal(UniqueViolation)
        |> or_fail_with("Expected the SQLSTATE UniqueViolation")
      }),
      it("reads the constraint name", fn() {
        // Arrange
        let failure =
          postgres_error_to_dream_error(
            with_reason(
              Server(with_sql_state(UniqueViolation, Some("users_email_key"))),
            ),
          )

        // Act
        let found = get_constraint_name(failure)

        // Assert
        found
        |> should
        |> be_some()
        |> be_equal("users_email_key")
        |> or_fail_with("Expected the constraint name users_email_key")
      }),
      it("reads the table name", fn() {
        // Arrange
        let failure =
          postgres_error_to_dream_error(
            with_reason(
              Server(with_sql_state(UniqueViolation, Some("users_email_key"))),
            ),
          )

        // Act
        let found = get_table_name(failure)

        // Assert
        found
        |> should
        |> be_some()
        |> be_equal("users")
        |> or_fail_with("Expected the table name users")
      }),
      it("reads the column name", fn() {
        // Arrange
        let failure =
          postgres_error_to_dream_error(
            with_reason(
              Server(with_sql_state(UniqueViolation, Some("users_email_key"))),
            ),
          )

        // Act
        let found = get_column_name(failure)

        // Assert
        found
        |> should
        |> be_some()
        |> be_equal("email")
        |> or_fail_with("Expected the column name email")
      }),
      it("describes a failure for a log line", fn() {
        // Arrange
        let failure =
          postgres_error_to_dream_error(
            with_reason(QueryTimeout(stopped_on_server: True)),
          )

        // Act
        let found = format_error(failure)

        // Assert
        found
        |> should
        |> be_equal("timeout: the query did not finish in time")
        |> or_fail_with(
          "Expected the kind timeout and the message of a query timeout",
        )
      }),
    ]),
  ])
}
