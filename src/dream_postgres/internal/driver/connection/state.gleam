//// The state of a connection process: its link, its running request, and the
//// requests that wait.

import dream_postgres/internal/driver/connection/copy_exchange.{
  type CopySession, type EndedCopy,
}
import dream_postgres/internal/driver/connection/outcome.{type Outcome}
import dream_postgres/internal/driver/connection/process_message.{
  type Message, type Prepared, type Request, type RunDetails,
  type StatementRequest,
}
import dream_postgres/internal/driver/connection/reply.{type ReplyTo}
import dream_postgres/internal/driver/connection/request_failure.{
  type FixedStatementError, type PrepareError, type RequestFailure,
  type RunError, type SimpleQueryError,
}
import dream_postgres/internal/driver/connection/settings.{type ConnectionConfig}
import dream_postgres/internal/driver/login.{type CancelKey}
import dream_postgres/internal/driver/query/copy_step.{type CopyState}
import dream_postgres/internal/driver/query/extended_query.{
  type PrepareAndRunState, type PrepareState, type RunState,
}
import dream_postgres/internal/driver/query/simple_query.{type SimpleQueryState}
import dream_postgres/internal/driver/query/step.{type AsynchronousMessage}
import dream_postgres/internal/driver/statement_cache.{
  type CachedStatement, type StatementCache,
}
import dream_postgres/internal/driver/transaction.{type TransactionTracker}
import dream_postgres/internal/driver/transport.{type Connection}
import gleam/dict.{type Dict}
import gleam/erlang/process.{type Subject, type Timer}
import gleam/option.{type Option}

pub type State(text) {
  State(
    config: ConnectionConfig(text),
    subject: Subject(Message(text)),
    link: Link(text),
    parameters: Dict(String, text),
    tracker: TransactionTracker(text),
    running: Option(Running(text)),
    /// The request that runs, with its deadline.
    current: Option(Current),
    /// The requests that wait, newest first.
    waiting: List(Ticket(text)),
    /// The number of the next request.
    next_id: Int,
    /// The key of this session for a CancelRequest.
    cancel_key: Option(CancelKey),
    /// The notices of the running request and the notifications since the
    /// last outcome, newest first.
    pending: List(AsynchronousMessage(text)),
    /// The last warning code (class 01) of the running request, for the
    /// span of a request whose result holds no notices.
    warning_code: Option(String),
    /// The named statements of this session.
    cache: StatementCache(text),
    /// A COPY that ended, until its caller finishes its side.
    copy: Option(EndedCopy(text)),
  )
}

/// The request that runs, with the state of its step.
pub type Running(text) {
  /// A prepare of the unnamed statement, with no cache.
  RunningPrepare(
    state: PrepareState(text),
    reply: ReplyTo(Result(Prepared(text), PrepareError(text))),
  )
  /// A run in one round trip on the unnamed statement, with no cache.
  RunningRun(
    state: PrepareAndRunState(text),
    reply: ReplyTo(Result(Outcome(text), RunError(text))),
  )
  RunningSimpleQuery(
    state: SimpleQueryState(text),
    reply: ReplyTo(Result(List(Outcome(text)), SimpleQueryError(text))),
  )
  /// A run of a fixed statement on the unnamed statement.
  RunningFixedStatementRun(
    state: PrepareAndRunState(text),
    reply: ReplyTo(Result(Outcome(text), FixedStatementError(text))),
  )
  /// A fixed statement with the simple query protocol.
  RunningFixedStatementSimpleQuery(
    state: SimpleQueryState(text),
    reply: ReplyTo(Result(List(Outcome(text)), FixedStatementError(text))),
  )
  /// A prepare under a new name, for the cache.
  RunningNamedPrepare(
    state: PrepareState(text),
    request: StatementRequest(text),
    name: String,
  )
  /// A run of a statement of the cache.
  RunningCachedRun(
    state: RunState(text),
    details: RunDetails(text),
    statement: CachedStatement(text),
  )
  RunningCopy(state: CopyState(text), session: CopySession(text))
}

pub type Link(text) {
  /// Connected and logged in. `bytes` are read but not decoded yet.
  Open(socket: Connection, bytes: BitArray)
  /// Lost. Requests are refused with `refusal` until the process connects
  /// again.
  Lost(refusal: RequestFailure(text))
}

/// A request that waits, with its number and its deadline timer. A
/// request with no deadline has no timer.
pub type Ticket(text) {
  Ticket(id: Int, request: Request(text), timer: Option(Timer))
}

/// The deadline of the request that runs. After the deadline, the caller
/// gets `DeadlinePassed`; `cancel_confirmed` says whether the server
/// stopped the statement with 57014. The request ends only when its step
/// ended and its cancel is done (`cancel_done`): the server handles a
/// CancelRequest on its own, and one that came late would stop the next
/// statement.
pub type Current {
  Current(
    id: Int,
    timer: Option(Timer),
    deadline_passed: Bool,
    cancel_confirmed: Bool,
    cancel_done: Bool,
  )
}

/// What finishes a step: the state, the socket for a next step of the
/// same request, and the step's outcome.
pub type Finisher(outcome, text) =
  fn(State(text), Connection, outcome) -> State(text)
