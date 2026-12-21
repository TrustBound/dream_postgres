//// The messages that a connection process receives, and the requests that they
//// carry.

import dream_postgres/error.{type RequestFault}
import dream_postgres/internal/driver/connection/copy_exchange.{
  type CopyNotice, type CopyPush, type CopyStartError,
}
import dream_postgres/internal/driver/connection/event.{type ConnectError}
import dream_postgres/internal/driver/connection/outcome.{type Outcome}
import dream_postgres/internal/driver/connection/reply.{type ReplyTo}
import dream_postgres/internal/driver/connection/request_failure.{
  type ChunkError, type FixedStatementError, type PrepareError, type RunError,
  type SettleError, type SimpleQueryError,
}
import dream_postgres/internal/driver/deadline.{type RequestDeadline}
import dream_postgres/internal/driver/fixed_statement.{type FixedStatement}
import dream_postgres/internal/driver/message.{
  type Format, type ServerReport, type TransactionStatus,
}
import dream_postgres/internal/driver/query/step.{type CopyDirection}
import dream_postgres/internal/driver/transport.{
  type ReceiveError, type SendError, type TransportError,
}
import dream_postgres/raw.{type Cell, type StatementDescription}
import gleam/dict.{type Dict}
import gleam/dynamic.{type Dynamic}
import gleam/erlang/process.{type Down, type ExitMessage, type Pid}
import gleam/erlang/reference.{type Reference}
import gleam/option.{type Option}

pub type Message(text) {
  /// A request, with how long it may take.
  Request(request: Request(text), deadline: RequestDeadline)
  /// The deadline of the request `id` passed.
  DeadlineReached(id: Int)
  /// The cancel of the request `id` sent its CancelRequest, or failed.
  CancelFinished(id: Int, result: Result(Nil, CancelFailure))
  /// The cancel of the request `id` had all its time.
  CancelOver(id: Int)
  SnapshotRequest(reply: ReplyTo(Snapshot(text)))
  StopRequest(reply: ReplyTo(Nil))
  SocketMessage(message: Dynamic)
  ReconnectNow(attempt: Int, previous_wait_milliseconds: Int)
  ExitSignal(exit: ExitMessage)
  /// A chunk of the COPY `id` from its caller. The process answers each
  /// chunk: when it went to the socket, or with the end of the COPY.
  SendChunk(
    id: Reference,
    chunk: BitArray,
    reply: ReplyTo(Result(Nil, ChunkError(text))),
  )
  /// A notice of the caller of the COPY `id`. A notice needs no answer.
  CopyNotice(id: Reference, notice: CopyNotice)
  /// A process that the connection process watches ended: the caller of a
  /// COPY.
  CallerDown(down: Down)
  /// Connects and logs in for the first time: the starter's only
  /// request. The process answers by the end of its own setup deadline.
  OpenRequest(reply: ReplyTo(Result(Nil, ConnectError(text))))
  /// A supervised process tries to connect and log in for the first time.
  /// A failed attempt sends it again after the reconnect backoff.
  OpenAttempt(attempt: Int, previous_wait_milliseconds: Int)
}

/// A request that goes to the server.
pub type Request(text) {
  StatementRequest(statement: StatementRequest(text))
  /// The transaction status after every request before it.
  SettledStatusRequest(
    reply: ReplyTo(Result(TransactionStatus, SettleError(text))),
  )
  SimpleQueryRequest(
    sql: text,
    reply: ReplyTo(Result(List(Outcome(text)), SimpleQueryError(text))),
  )
  /// A fixed statement, prepared and run in one round trip.
  FixedStatementRunRequest(
    sql: FixedStatement,
    parameters: List(Int),
    reply: ReplyTo(Result(Outcome(text), FixedStatementError(text))),
  )
  /// A fixed statement, with the simple query protocol.
  FixedStatementSimpleQueryRequest(
    sql: FixedStatement,
    reply: ReplyTo(Result(List(Outcome(text)), FixedStatementError(text))),
  )
  /// A COPY. The answer comes when the server started it.
  CopyRequest(
    id: Reference,
    direction: CopyDirection,
    sql: text,
    caller: Pid,
    /// Where the process pushes the rows and the end of the COPY.
    pushes: ReplyTo(CopyPush(text)),
    reply: ReplyTo(Result(Nil, CopyStartError(text))),
  )
}

/// A request about one statement, which the statement cache serves.
pub type StatementRequest(text) {
  PrepareStatement(
    sql: text,
    source: DescriptionSource,
    reply: ReplyTo(Result(Prepared(text), PrepareError(text))),
  )
  RunStatement(details: RunDetails(text))
}

/// Where the description of a prepare comes from when the cache holds the
/// statement.
pub type DescriptionSource {
  /// The cache's description, from the statement's last prepare.
  CachedDescription
  /// The server's description now: the cached statement is closed and
  /// prepared again.
  ServerDescription
}

/// What a run needs. `previous` is the description of a statement that
/// the server made the driver prepare again: the run goes on only when
/// the new description is the same.
pub type RunDetails(text) {
  RunDetails(
    sql: text,
    parameters: List(Cell),
    result_formats: List(Format),
    reply: ReplyTo(Result(Outcome(text), RunError(text))),
    previous: Option(StatementDescription(text)),
  )
}

/// A prepared statement, with the last warning code of its prepare for
/// its span.
pub type Prepared(text) {
  Prepared(
    description: StatementDescription(text),
    warning_code: Option(String),
  )
}

/// What a caller can read of the connection without a request to the
/// server.
pub type Snapshot(text) {
  Snapshot(
    transaction_status: TransactionStatus,
    aborted_by: Option(ServerReport(text)),
    parameters: Dict(String, text),
  )
}

/// Why a cancel did not reach the server.
pub type CancelFailure {
  CancelUnreachable(error: TransportError)
  CancelNotSent(error: SendError)
  CancelNotAnswered(error: ReceiveError)
  CancelUnencodable(error: RequestFault)
}
