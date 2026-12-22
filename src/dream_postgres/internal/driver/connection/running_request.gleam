//// A request that runs: it sends the step of the request, reads the answer of
//// the server message by message, and goes on to the next step, or to the next
//// request.

import dream_postgres/error.{type RequestFault}
import dream_postgres/internal/driver/connection/cancel.{handle_cancel_answer}
import dream_postgres/internal/driver/connection/copy_exchange.{
  type CopyPush, type CopySession, type CopyStartError, CopySession,
  StartUnencodable,
}
import dream_postgres/internal/driver/connection/copy_process.{
  copy_result, copy_row, create_deadline_result, get_running_copy, handle_copy,
  paused,
}
import dream_postgres/internal/driver/connection/event.{
  type ConnectionEnd, type LossReason, ConnectionLost, ProtocolViolation,
  ServerEndedConnection,
}
import dream_postgres/internal/driver/connection/extended_query_process.{
  fixed_statement_run_finisher, handle_prepare, handle_prepare_refusal,
  prepare_finisher, run_failure, run_finisher,
}
import dream_postgres/internal/driver/connection/idle_messages.{
  handle_idle_message,
}
import dream_postgres/internal/driver/connection/notices.{
  add_asynchronous_messages, get_pending, handle_step, is_notification,
}
import dream_postgres/internal/driver/connection/outcome.{
  type Outcome, Outcome, UndecodableMessage, UnexpectedServerMessage,
}
import dream_postgres/internal/driver/connection/process_message.{
  type Prepared, type Request, type RunDetails, type StatementRequest,
  CachedDescription, CopyRequest, FixedStatementRunRequest,
  FixedStatementSimpleQueryRequest, PrepareStatement, Prepared, RunDetails,
  RunStatement, ServerDescription, SettledStatusRequest, SimpleQueryRequest,
  StatementRequest,
}
import dream_postgres/internal/driver/connection/reconnection.{
  handle_connected_loss, lose, run_loss_delivery,
}
import dream_postgres/internal/driver/connection/refusal.{
  handle_query_encoding_error, handle_statement_encoding_error,
  handle_ticket_refusal, serialize_all, statement_sql,
}
import dream_postgres/internal/driver/connection/reply.{type ReplyTo, reply}
import dream_postgres/internal/driver/connection/request_deadline.{
  handle_deadline, has_deadline_passed, stop_current,
}
import dream_postgres/internal/driver/connection/request_failure.{
  type FixedStatementError, type PrepareError, type RequestFailure,
  type RunError, type SettleError, type SimpleQueryError, RunRefused,
  RunStatementChanged,
}
import dream_postgres/internal/driver/connection/settings.{
  CacheStatements, UnnamedStatements,
}
import dream_postgres/internal/driver/connection/simple_query_process.{
  fixed_statement_simple_query_finisher, simple_query_finisher,
}
import dream_postgres/internal/driver/connection/state.{
  type Finisher, type Running, type State, type Ticket, Current, Lost, Open,
  RunningCachedRun, RunningCopy, RunningFixedStatementRun,
  RunningFixedStatementSimpleQuery, RunningNamedPrepare, RunningPrepare,
  RunningRun, RunningSimpleQuery, State,
}
import dream_postgres/internal/driver/decode.{deserialize_backend}
import dream_postgres/internal/driver/fixed_statement.{type FixedStatement}
import dream_postgres/internal/driver/login/login_config.{session_text}
import dream_postgres/internal/driver/message.{
  type BackendEvent, type ServerReport, type TransactionStatus, Decoded, Idle,
  NeedMoreBytes,
}
import dream_postgres/internal/driver/query/copy_step.{
  type CopyState, type CopyStep, CopyConnectionEnded, CopyFinished, CopyRow,
  CopySend, CopyStarted, CopyWait, handle_copy_step, start_copy,
}
import dream_postgres/internal/driver/query/extended_query.{
  type PrepareAndRunState, type PrepareState, type RunState,
  handle_prepare_and_run, handle_prepare_step, handle_run,
  start_fixed_statement_run, start_prepare, start_prepare_and_run,
  start_prepare_closing, start_run,
}
import dream_postgres/internal/driver/query/simple_query.{
  type SimpleQueryState, handle_simple_query, start_fixed_statement_simple_query,
  start_simple_query,
}
import dream_postgres/internal/driver/query/step.{
  type AsynchronousMessage, type CopyDirection, type CopyResult, type Failure,
  type FixedStatementStart, type Start, type Step, type UnexpectedMessage,
  ConnectionEnded, CopyNotSupported, Finished, Send, ServerError, Wait,
} as query_step
import dream_postgres/internal/driver/statement_cache.{
  type CachedStatement, CachedStatement, create_name, forget, insert, lookup,
  remove_oldest_entry, remove_stale_entries,
}
import dream_postgres/internal/driver/transaction.{
  apply_step, get_transaction_status as tracked_status,
}
import dream_postgres/internal/driver/transport.{
  type Connection, type SendError, load_received_bytes, send,
}
import dream_postgres/raw.{type CommandResult, type StatementDescription}
import gleam/bool.{guard}
import gleam/erlang/process.{type Pid, demonitor_process, monitor}
import gleam/erlang/reference.{type Reference}
import gleam/list.{filter, fold, reverse}
import gleam/option.{None, Some, is_some, map}
import gleam/result.{map_error}

/// Keep whole deliveries and buffered frames intact. A partial frame
/// needs a new binary only when the socket supplies more bytes.
pub fn join_bytes(buffer: BitArray, more: BitArray) -> BitArray {
  case buffer, more {
    <<>>, _ -> more
    _, <<>> -> buffer
    _, _ -> <<buffer:bits, more:bits>>
  }
}

/// Decodes and handles each whole message of the buffer.
pub fn handle_messages(state: State(text)) -> State(text) {
  handle_messages_with(state, <<>>)
}

/// A request runs at once when no request is in progress and no ended
/// COPY waits for its caller. A request is in progress from its start
/// until `next_request` ends it: while a step runs, and also after its
/// step ended while the cancel of its deadline is not done yet, so that
/// cancel can never reach the next request.
///
/// Why the close of the cancel socket is enough (PostgreSQL 16 source):
/// the child that takes a CancelRequest sends SIGINT two times, to the
/// backend and to its process group (postmaster.c signal_child,
/// kill(pid) then kill(-pid)), and exits only after that, which closes
/// the socket (postmaster.c processCancelRequest, ProcessStartupPacket).
/// So when the driver sees the close, both signals are pending on the
/// backend. A pending signal is handled before the backend runs more of
/// its own code, so before it can read the next request. Handled during
/// the statement, it ends that statement with 57014; handled in error
/// recovery, the recovery clears it (postgres.c PostgresMain, the
/// sigsetjmp block); handled while the backend waits for a command, it is
/// dropped, because ProcessInterrupts ignores a cancel while
/// DoingCommandRead and PostgresMain checks for interrupts before it sets
/// DoingCommandRead to false (postgres.c ProcessInterrupts and step 5 of
/// the main loop). The next request therefore never meets an old cancel.
pub fn handle_request(state: State(text), ticket: Ticket(text)) -> State(text) {
  case state.current, state.copy, state.link {
    None, None, Open(socket:, ..) -> start_request(ticket, state, socket)
    Some(_in_progress), _, _ | _, Some(_copy), _ ->
      State(..state, waiting: [ticket, ..state.waiting])
    None, None, Lost(refusal:) -> handle_refusal(ticket, refusal, state)
  }
}

/// A socket call that failed loses the connection.
pub fn handle_socket_error(
  state: State(text),
  called: Result(Nil, LossReason),
  socket: Connection,
) -> State(text) {
  case called {
    Ok(Nil) -> state
    Error(reason) -> handle_write_failure(state, reason, socket)
  }
}

/// When no step runs, and no cancel of it is under way, the current
/// request is done: its timer stops, and the oldest waiting request
/// starts, if one waits.
pub fn run_next_request(state: State(text)) -> State(text) {
  case state.running, state.current {
    Some(_running), _ -> state
    None, Some(Current(deadline_passed: True, cancel_done: False, ..)) -> state
    None, _ -> start_waiting(stop_current(state))
  }
}

pub fn sent(
  state: State(text),
  sent: Result(Nil, SendError),
  socket: Connection,
) -> State(text) {
  handle_socket_error(state, sent |> map_error(run_loss_delivery), socket)
}

/// A write failed. The server may have sent its last messages before the
/// failure, for example the FATAL error of a session that it ends, and
/// then closed: the process reads them first, so that error wins. If
/// they do not end the connection, the failure of the write does.
pub fn handle_write_failure(
  state: State(text),
  reason: LossReason,
  socket: Connection,
) -> State(text) {
  handle_messages_with(state, load_received_bytes(socket))
  |> handle_connected_loss(ConnectionLost(reason), socket)
}

/// The server ended the COPY. Its caller gets the result now: with its
/// start, or as a push. After a deadline the result is `DeadlinePassed`.
fn copy_finished(
  state: State(text),
  session: CopySession(text),
  outcome: query_step.Outcome(CopyResult, Failure(text), text),
) -> State(text) {
  let state = handle_step(state, outcome.asynchronous_messages)
  let tracker = apply_step(state.tracker, outcome)
  let warning_code = state.warning_code
  let #(state, ended) = copy_result(state, outcome)
  let ended = create_deadline_result(state, ended)
  State(..state, tracker:, copy: handle_copy(session, ended, warning_code))
  |> run_next_request
}

fn advance(
  state: State(text),
  running: Running(text),
  message: BackendEvent(text),
  socket: Connection,
) -> State(text) {
  case running {
    RunningPrepare(state: step_state, reply: reply_to) ->
      state
      |> run_prepare(running, step_state, reply_to, message, socket)
    RunningRun(state: step_state, reply: reply_to) ->
      state |> run_run(running, step_state, reply_to, message, socket)
    RunningSimpleQuery(state: step_state, reply: reply_to) ->
      state |> run_query(running, step_state, reply_to, message, socket)
    RunningFixedStatementRun(state: step_state, reply: reply_to) ->
      state
      |> run_fixed_statement_run(running, step_state, reply_to, message, socket)
    RunningFixedStatementSimpleQuery(state: step_state, reply: reply_to) ->
      state
      |> run_fixed_statement_query(
        running,
        step_state,
        reply_to,
        message,
        socket,
      )
    RunningNamedPrepare(state: step_state, request:, name:) ->
      state
      |> handle_named_prepare(
        running,
        step_state,
        request,
        name,
        message,
        socket,
      )
    RunningCachedRun(state: step_state, details:, statement:) ->
      state
      |> run_cached_run(
        running,
        step_state,
        details,
        statement,
        message,
        socket,
      )
    RunningCopy(state: step_state, session:) ->
      handle_copy_result(
        state,
        handle_copy_step(step_state, message),
        session,
        running,
        socket,
      )
  }
}

fn run_prepare(
  state: State(text),
  running: Running(text),
  step_state: PrepareState(text),
  reply_to: ReplyTo(Result(Prepared(text), PrepareError(text))),
  message: BackendEvent(text),
  socket: Connection,
) -> State(text) {
  follow(
    state,
    handle_prepare_step(step_state, message),
    RunningPrepare(_, reply_to),
    prepare_finisher(reply_to),
    running,
    socket,
  )
}

fn run_run(
  state: State(text),
  running: Running(text),
  step_state: PrepareAndRunState(text),
  reply_to: ReplyTo(Result(Outcome(text), RunError(text))),
  message: BackendEvent(text),
  socket: Connection,
) -> State(text) {
  follow(
    state,
    handle_prepare_and_run(step_state, message),
    RunningRun(_, reply_to),
    run_finisher(reply_to),
    running,
    socket,
  )
}

fn run_query(
  state: State(text),
  running: Running(text),
  step_state: SimpleQueryState(text),
  reply_to: ReplyTo(Result(List(Outcome(text)), SimpleQueryError(text))),
  message: BackendEvent(text),
  socket: Connection,
) -> State(text) {
  follow(
    state,
    handle_simple_query(step_state, message),
    RunningSimpleQuery(_, reply_to),
    simple_query_finisher(reply_to),
    running,
    socket,
  )
}

fn run_fixed_statement_run(
  state: State(text),
  running: Running(text),
  step_state: PrepareAndRunState(text),
  reply_to: ReplyTo(Result(Outcome(text), FixedStatementError(text))),
  message: BackendEvent(text),
  socket: Connection,
) -> State(text) {
  follow(
    state,
    handle_prepare_and_run(step_state, message),
    RunningFixedStatementRun(_, reply_to),
    fixed_statement_run_finisher(reply_to),
    running,
    socket,
  )
}

fn run_fixed_statement_query(
  state: State(text),
  running: Running(text),
  step_state: SimpleQueryState(text),
  reply_to: ReplyTo(Result(List(Outcome(text)), FixedStatementError(text))),
  message: BackendEvent(text),
  socket: Connection,
) -> State(text) {
  follow(
    state,
    handle_simple_query(step_state, message),
    RunningFixedStatementSimpleQuery(_, reply_to),
    fixed_statement_simple_query_finisher(reply_to),
    running,
    socket,
  )
}

fn handle_named_prepare(
  state: State(text),
  running: Running(text),
  step_state: PrepareState(text),
  request: StatementRequest(text),
  name: String,
  message: BackendEvent(text),
  socket: Connection,
) -> State(text) {
  follow(
    state,
    handle_prepare_step(step_state, message),
    RunningNamedPrepare(_, request, name),
    named_prepare_finisher(request, name),
    running,
    socket,
  )
}

fn run_cached_run(
  state: State(text),
  running: Running(text),
  step_state: RunState(text),
  details: RunDetails(text),
  statement: CachedStatement(text),
  message: BackendEvent(text),
  socket: Connection,
) -> State(text) {
  follow(
    state,
    handle_run(step_state, message),
    RunningCachedRun(_, details, statement),
    cached_run_finisher(details, statement),
    running,
    socket,
  )
}

fn begin(
  state: State(text),
  request: Request(text),
  socket: Connection,
) -> State(text) {
  case request {
    SimpleQueryRequest(sql:, reply: reply_to) ->
      start_simple_query_request(state, sql, reply_to, socket)
    FixedStatementRunRequest(sql:, parameters:, reply: reply_to) ->
      start_fixed_statement_request(state, sql, parameters, reply_to, socket)
    FixedStatementSimpleQueryRequest(sql:, reply: reply_to) ->
      start_fixed_simple_query_request(state, sql, reply_to, socket)
    StatementRequest(statement) -> start_statement(state, statement, socket)
    SettledStatusRequest(reply: reply_to) ->
      get_answer_settled_status(state, reply_to)
    CopyRequest(id:, direction:, sql:, caller:, pushes:, reply: reply_to) ->
      start_copy_request(
        state,
        id,
        direction,
        sql,
        caller,
        pushes,
        reply_to,
        socket,
      )
  }
}

fn start_simple_query_request(
  state: State(text),
  sql: text,
  reply_to: ReplyTo(Result(List(Outcome(text)), SimpleQueryError(text))),
  socket: Connection,
) -> State(text) {
  start_step(
    state,
    start_simple_query(sql),
    RunningSimpleQuery(_, reply_to),
    socket,
    run: handle_query_encoding_error(reply_to, _),
  )
}

fn start_fixed_statement_request(
  state: State(text),
  sql: FixedStatement,
  parameters: List(Int),
  reply_to: ReplyTo(Result(Outcome(text), FixedStatementError(text))),
  socket: Connection,
) -> State(text) {
  start_fixed_statement_step(
    state,
    start_fixed_statement_run(sql, parameters),
    socket,
    run: RunningFixedStatementRun(_, reply_to),
  )
}

fn start_fixed_simple_query_request(
  state: State(text),
  sql: FixedStatement,
  reply_to: ReplyTo(Result(List(Outcome(text)), FixedStatementError(text))),
  socket: Connection,
) -> State(text) {
  start_fixed_statement_step(
    state,
    start_fixed_statement_simple_query(sql),
    socket,
    run: RunningFixedStatementSimpleQuery(_, reply_to),
  )
}

fn get_answer_settled_status(
  state: State(text),
  reply_to: ReplyTo(Result(TransactionStatus, SettleError(text))),
) -> State(text) {
  reply(reply_to, Ok(tracked_status(state.tracker)))
  run_next_request(state)
}

fn start_copy_request(
  state: State(text),
  id: Reference,
  direction: CopyDirection,
  sql: text,
  caller: Pid,
  pushes: ReplyTo(CopyPush(text)),
  reply_to: ReplyTo(Result(Nil, CopyStartError(text))),
  socket: Connection,
) -> State(text) {
  let session =
    CopySession(
      id:,
      monitor: monitor(caller),
      start: Some(reply_to),
      pushes:,
      waiting_chunks: [],
      finished: False,
      row_pushed: False,
    )
  start_copy_session(state, start_copy(sql, direction), session, socket)
}

/// Sends the first messages of a COPY. A message that cannot be written
/// fails the request before any byte goes out.
fn start_copy_session(
  state: State(text),
  start: Start(CopyState(text), text),
  session: CopySession(text),
  socket: Connection,
) -> State(text) {
  case serialize_all(start.messages, session_text(state.config.login)) {
    Ok(bytes) ->
      get_running_copy(state, start.state, session)
      |> sent(send(bytes, socket), socket)
    Error(error) -> {
      map(session.start, reply(_, Error(StartUnencodable(error))))
      demonitor_process(session.monitor)
      run_next_request(state)
    }
  }
}

fn start_statement(
  state: State(text),
  statement: StatementRequest(text),
  socket: Connection,
) -> State(text) {
  case state.config.statements {
    UnnamedStatements -> start_unnamed(state, statement, socket)
    CacheStatements(_) -> find_catalog_type(state, statement, socket)
  }
}

fn start_unnamed(
  state: State(text),
  statement: StatementRequest(text),
  socket: Connection,
) -> State(text) {
  case statement {
    PrepareStatement(sql:, reply: reply_to, ..) ->
      start_step(
        state,
        start_prepare("", sql),
        RunningPrepare(_, reply_to),
        socket,
        run: handle_statement_encoding_error(statement, _),
      )
    RunStatement(details) ->
      start_step(
        state,
        start_prepare_and_run(
          details.sql,
          details.parameters,
          details.result_formats,
        ),
        RunningRun(_, details.reply),
        socket,
        run: handle_statement_encoding_error(statement, _),
      )
  }
}

fn cached_run_finisher(
  details: RunDetails(text),
  statement: CachedStatement(text),
) -> Finisher(query_step.Outcome(CommandResult, Failure(text), text), text) {
  fn(state, socket, outcome) {
    get_finish_cached_run(state, outcome, details, statement, socket)
  }
}

/// SQLSTATE 0A000 (the cached plan must not change its result type) and
/// 26000 (no such prepared statement) mean that the cached statement is
/// stale: it leaves the cache. Outside a transaction, the run prepares the
/// statement again and runs one more time. Inside one, the error goes to
/// the caller, because the transaction failed.
fn get_cached_run_refused(
  state: State(text),
  details: RunDetails(text),
  cached: CachedStatement(text),
  report: ServerReport(text),
  status: TransactionStatus,
  socket: Connection,
) -> State(text) {
  let stale = is_stale_plan(report)
  let state = case stale {
    True -> State(..state, cache: forget(state.cache, cached))
    False -> state
  }
  retry_cached_run(stale, details, status, state, cached, report, socket)
}

fn get_finish_cached_run(
  state: State(text),
  outcome: query_step.Outcome(CommandResult, Failure(text), text),
  details: RunDetails(text),
  cached: CachedStatement(text),
  socket: Connection,
) -> State(text) {
  let state = handle_step(state, outcome.asynchronous_messages)
  let state = State(..state, tracker: apply_step(state.tracker, outcome))
  handle_cached_result(outcome, cached, state, details, socket)
}

fn get_finish_named_prepare(
  state: State(text),
  outcome: query_step.Outcome(
    StatementDescription(text),
    ServerReport(text),
    text,
  ),
  request: StatementRequest(text),
  name: String,
  socket: Connection,
) -> State(text) {
  let state = handle_step(state, outcome.asynchronous_messages)
  let state = State(..state, tracker: handle_prepare(state.tracker, outcome))
  case outcome.result {
    Ok(description) -> {
      let sql = statement_sql(request)
      let cache = insert(state.cache, sql, name, description)
      prepared(
        State(..state, cache:),
        request,
        CachedStatement(sql, name, description),
        socket,
      )
    }
    Error(report) -> {
      handle_prepare_refusal(request, report, outcome.status)
      state
    }
  }
}

/// Goes on with a step: sends what it asks, waits, or finishes it.
fn follow(
  state: State(text),
  step: Result(Step(step_state, outcome, text), UnexpectedMessage(text)),
  running: fn(step_state) -> Running(text),
  finish: Finisher(outcome, text),
  current: Running(text),
  socket: Connection,
) -> State(text) {
  case step {
    Ok(Wait(step_state)) -> State(..state, running: Some(running(step_state)))
    Ok(Send(bytes, step_state)) ->
      State(..state, running: Some(running(step_state)))
      |> sent(send(bytes, socket), socket)
    Ok(Finished(outcome)) ->
      handle_deadline(state, current)
      |> finish(socket, outcome)
      |> run_next_request
    Ok(ConnectionEnded(report, messages)) ->
      ended(state, current, report, messages, socket)
    Error(unexpected) ->
      failed(
        state,
        current,
        ProtocolViolation(UnexpectedServerMessage(unexpected)),
        socket,
      )
  }
}

/// Goes on with a COPY: tells its caller of the start and of each row,
/// sends what the step asks, waits, or ends it.
fn handle_copy_result(
  state: State(text),
  step: Result(CopyStep(text), UnexpectedMessage(text)),
  session: CopySession(text),
  current: Running(text),
  socket: Connection,
) -> State(text) {
  case step {
    Ok(CopyWait(copy_state)) -> get_running_copy(state, copy_state, session)
    Ok(CopySend(bytes, copy_state)) ->
      get_running_copy(state, copy_state, session)
      |> sent(send(bytes, socket), socket)
    Ok(CopyStarted(copy_state)) -> handle_copy_start(session, state, copy_state)
    Ok(CopyRow(row, copy_state)) -> copy_row(state, copy_state, session, row)
    Ok(CopyFinished(outcome)) -> copy_finished(state, session, outcome)
    Ok(CopyConnectionEnded(report, messages)) ->
      ended(state, current, report, messages, socket)
    Error(unexpected) ->
      failed(
        state,
        current,
        ProtocolViolation(UnexpectedServerMessage(unexpected)),
        socket,
      )
  }
}

fn handle_server_message(
  state: State(text),
  message: BackendEvent(text),
  socket: Connection,
) -> State(text) {
  case state.running {
    Some(running) ->
      advance(
        State(..handle_cancel_answer(state, message), running: None),
        running,
        message,
        socket,
      )
    None -> handle_idle_message(state, message, socket)
  }
}

fn find_catalog_type(
  state: State(text),
  statement: StatementRequest(text),
  socket: Connection,
) -> State(text) {
  let sql = statement_sql(statement)
  let #(cache, found) = lookup(state.cache, sql)
  let state = State(..state, cache:)
  case found {
    Some(cached) -> run_cached_statement(state, statement, cached, socket)
    None -> run_named_prepare(state, statement, socket)
  }
}

fn named_prepare_finisher(
  request: StatementRequest(text),
  name: String,
) -> Finisher(
  query_step.Outcome(StatementDescription(text), ServerReport(text), text),
  text,
) {
  fn(state, socket, outcome) {
    get_finish_named_prepare(state, outcome, request, name, socket)
  }
}

/// Prepares the statement under a new name. On a full cache, the least
/// recently used statement leaves it first, and each statement that left
/// the cache is closed on the server in the same round trip.
fn run_named_prepare(
  state: State(text),
  statement: StatementRequest(text),
  socket: Connection,
) -> State(text) {
  let cache = remove_oldest_entry(state.cache)
  let #(cache, name) = create_name(cache)
  let #(cache, closing) = remove_stale_entries(cache)
  start_step(
    State(..state, cache:),
    start_prepare_closing(closing, name, statement_sql(statement)),
    RunningNamedPrepare(_, statement, name),
    socket,
    run: handle_statement_encoding_error(statement, _),
  )
}

fn prepared(
  state: State(text),
  request: StatementRequest(text),
  cached: CachedStatement(text),
  socket: Connection,
) -> State(text) {
  case request {
    PrepareStatement(reply: reply_to, ..) -> {
      let prepared =
        Prepared(cached.description, warning_code: state.warning_code)
      reply(reply_to, Ok(prepared))
      state
    }
    RunStatement(details) -> run_prepared(state, details, cached, socket)
  }
}

fn handle_buffer(state: State(text), bytes: BitArray, socket: Connection) {
  case bytes {
    <<>> -> state
    _ -> parse_message(state, bytes, socket)
  }
}

fn parse_message(
  state: State(text),
  bytes: BitArray,
  socket: Connection,
) -> State(text) {
  case deserialize_backend(bytes, session_text(state.config.login)) {
    Ok(Decoded(message, rest)) ->
      State(..state, link: Open(socket, rest))
      |> handle_server_message(message, socket)
      |> handle_messages
    Ok(NeedMoreBytes) -> State(..state, link: Open(socket, bytes))
    Error(error) ->
      lose(state, ProtocolViolation(UndecodableMessage(error)), socket)
  }
}

/// Decodes and handles each whole message of the buffer, followed by
/// `received`.
fn handle_messages_with(state: State(text), received: BitArray) -> State(text) {
  use <- guard(paused(state), state)
  case state.link {
    Open(socket:, bytes:) ->
      handle_buffer(state, join_bytes(bytes, received), socket)
    Lost(..) -> state
  }
}

fn run_cached(
  state: State(text),
  details: RunDetails(text),
  cached: CachedStatement(text),
  socket: Connection,
) -> State(text) {
  start_step(
    state,
    start_run(cached.name, details.parameters, details.result_formats),
    RunningCachedRun(_, details, cached),
    socket,
    run: handle_statement_encoding_error(RunStatement(details), _),
  )
}

/// A run after a prepare goes on, unless the server made the driver
/// prepare again and the description changed.
fn run_prepared(
  state: State(text),
  details: RunDetails(text),
  cached: CachedStatement(text),
  socket: Connection,
) -> State(text) {
  use <- guard(has_deadline_passed(state), state)
  case details.previous {
    Some(previous) if previous != cached.description -> {
      reply(details.reply, Error(RunStatementChanged(cached.description)))
      state
    }
    _ -> run_cached(state, details, cached, socket)
  }
}

/// A run uses the statement of the cache, and so does a prepare that
/// takes the cache's description. A prepare that wants the server's
/// description now closes the cached statement and prepares it again
/// under a new name, in one round trip, and the cache keeps what the
/// server answered (see `describe_current`).
fn run_cached_statement(
  state: State(text),
  statement: StatementRequest(text),
  cached: CachedStatement(text),
  socket: Connection,
) -> State(text) {
  case statement {
    PrepareStatement(source: CachedDescription, reply: reply_to, ..) ->
      handle_cached_statement(reply_to, cached, state)
    PrepareStatement(source: ServerDescription, ..) ->
      prepare_uncached_statement(state, cached, statement, socket)
    RunStatement(details) -> run_cached(state, details, cached, socket)
  }
}

/// Sends the first messages of a step of a fixed statement, whose
/// bytes cannot fail to encode.
fn start_fixed_statement_step(
  state: State(text),
  start: FixedStatementStart(step_state),
  socket: Connection,
  run running: fn(step_state) -> Running(text),
) -> State(text) {
  State(..state, running: Some(running(start.state)))
  |> sent(send(start.bytes, socket), socket)
}

/// Sends the first messages of a step. A message that cannot be written
/// fails the request before any byte goes out.
fn start_step(
  state: State(text),
  start: Start(step_state, text),
  running: fn(step_state) -> Running(text),
  socket: Connection,
  run fail: fn(RequestFault) -> Nil,
) -> State(text) {
  case serialize_all(start.messages, session_text(state.config.login)) {
    Ok(bytes) ->
      State(..state, running: Some(running(start.state)))
      |> sent(send(bytes, socket), socket)
    Error(error) -> {
      fail(error)
      run_next_request(state)
    }
  }
}

fn start_waiting(state: State(text)) -> State(text) {
  // The server and its cancellation are done. A caller can still be
  // holding a COPY row. Keep its result, but retire the request first so
  // that a late cancel timer cannot disconnect the settled backend.
  use <- guard(is_some(state.copy), state)
  case reverse(state.waiting) {
    [oldest, ..others] ->
      handle_request(State(..state, waiting: reverse(others)), oldest)
    [] -> state
  }
}

fn ended(
  state: State(text),
  current: Running(text),
  report: ServerReport(text),
  messages: List(AsynchronousMessage(text)),
  socket: Connection,
) -> State(text) {
  let state = fold(messages, state, add_asynchronous_messages)
  failed(state, current, ServerEndedConnection(report), socket)
}

/// The request failed in a way that leaves the connection in an unknown
/// state: the caller gets the end, and the process connects again.
fn failed(
  state: State(text),
  current: Running(text),
  end: ConnectionEnd(text),
  socket: Connection,
) -> State(text) {
  lose(State(..state, running: Some(current)), end, socket)
}

fn start_request(ticket: Ticket(text), state: State(text), socket: Connection) {
  let current = Current(ticket.id, ticket.timer, False, False, False)
  State(
    ..state,
    current: Some(current),
    pending: filter(state.pending, is_notification),
    warning_code: None,
  )
  |> begin(ticket.request, socket)
}

fn handle_refusal(
  ticket: Ticket(text),
  refusal: RequestFailure(text),
  state: State(text),
) {
  handle_ticket_refusal(ticket, refusal)
  state
}

fn is_stale_plan(report: ServerReport(text)) -> Bool {
  report.code == "0A000" || report.code == "26000"
}

fn handle_cached_refusal(
  details: RunDetails(text),
  report: ServerReport(text),
  status: TransactionStatus,
  state: State(text),
) {
  reply(details.reply, Error(RunRefused(report, status)))
  state
}

fn retry_cached_run(
  stale: Bool,
  details: RunDetails(text),
  status: TransactionStatus,
  state: State(text),
  cached: CachedStatement(text),
  report: ServerReport(text),
  socket: Connection,
) {
  case stale, details.previous, status {
    True, None, Idle ->
      find_catalog_type(
        state,
        RunStatement(RunDetails(..details, previous: Some(cached.description))),
        socket,
      )
    _, _, _ -> handle_cached_refusal(details, report, status, state)
  }
}

fn handle_cached_success(
  cached: CachedStatement(text),
  command: CommandResult,
  outcome: query_step.Outcome(CommandResult, Failure(text), text),
  state: State(text),
  details: RunDetails(text),
) {
  let outcome =
    Outcome(cached.description.columns, command, [], [], outcome.status)
  let #(state, single) = get_pending(state, outcome)
  reply(details.reply, Ok(single))
  state
}

fn handle_cached_failure(
  details: RunDetails(text),
  failure: Failure(text),
  outcome: query_step.Outcome(CommandResult, Failure(text), text),
  state: State(text),
) {
  reply(details.reply, Error(run_failure(failure, outcome.status)))
  state
}

fn handle_cached_result(
  outcome: query_step.Outcome(CommandResult, Failure(text), text),
  cached: CachedStatement(text),
  state: State(text),
  details: RunDetails(text),
  socket: Connection,
) {
  case outcome.result {
    Ok(command) ->
      handle_cached_success(cached, command, outcome, state, details)
    Error(ServerError(report)) ->
      get_cached_run_refused(
        state,
        details,
        cached,
        report,
        outcome.status,
        socket,
      )
    Error(CopyNotSupported(..) as failure) ->
      handle_cached_failure(details, failure, outcome, state)
  }
}

fn handle_copy_start(
  session: CopySession(text),
  state: State(text),
  copy_state: CopyState(text),
) {
  map(session.start, reply(_, Ok(Nil)))
  get_running_copy(state, copy_state, CopySession(..session, start: None))
}

fn handle_cached_statement(
  reply_to: ReplyTo(Result(Prepared(text), PrepareError(text))),
  cached: CachedStatement(text),
  state: State(text),
) {
  reply(reply_to, Ok(Prepared(cached.description, warning_code: None)))
  run_next_request(state)
}

fn prepare_uncached_statement(
  state: State(text),
  cached: CachedStatement(text),
  statement: StatementRequest(text),
  socket: Connection,
) {
  let cache = forget(state.cache, cached)
  run_named_prepare(State(..state, cache:), statement, socket)
}
