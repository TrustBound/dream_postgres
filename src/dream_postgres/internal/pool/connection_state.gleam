//// The state that every call on a connection shares: the connection
//// itself, the settings of its pool, the one connection that a callback
//// holds, and the functions that hold it and run SQL on it. The public
//// modules `pool`, `query`, `copy`, `transaction` and `boot_check` all
//// work on this state.

import dream_errors.{type Error, map_cause}
import dream_postgres/error.{
  type PostgresError, type Reason, type ServerError, InterceptorFailed,
  PoolStopped, postgres_error_to_dream_error,
}
import dream_postgres/interceptor.{
  type Answer, type Interceptor, type Outcome, type Request, CopyFromAnswer,
  CopyToAnswer, Request, Sql, SqlAnswer, StatementAnswer,
}
import dream_postgres/internal/copy/executor.{
  copy_from_database, copy_to_database,
}
import dream_postgres/internal/driver/catalog.{type Catalog}
import dream_postgres/internal/driver/connection/call as connection_call
import dream_postgres/internal/driver/connection/outcome
import dream_postgres/internal/driver/connection/simple_query.{run_simple_query}
import dream_postgres/internal/driver/connection/statement.{
  set_span_text, statement,
}
import dream_postgres/internal/driver/connection/status.{get_abort_reason}
import dream_postgres/internal/driver/deadline.{type RequestDeadline}
import dream_postgres/internal/driver/pool as driver_pool
import dream_postgres/internal/driver/pool/holds.{attachment, get_selection} as pool_holds
import dream_postgres/internal/driver/pool/pool_failure.{
  type PoolNotRunning, PoolNotRunning,
}
import dream_postgres/internal/driver/pool/pool_message.{
  type Pool, type Selection,
}
import dream_postgres/internal/error/failure.{failure}
import dream_postgres/internal/error/report.{report_to_server_error}
import dream_postgres/internal/query/driver_executor.{
  create_checkout_error_reason, create_connection_state_error_reason,
  create_simple_query_error_reason,
}
import dream_postgres/internal/query/runner.{
  type LowestLayer, AnsweringLayer, DatabaseLayer, intercept,
}
import dream_postgres/internal/recorder/replay.{type Replay}
import dream_postgres/internal/recorder/secrets.{type Secrets}
import dream_postgres/raw.{type CommandResult}
import dream_postgres/recorder.{type Recorder}
import gleam/list.{append}
import gleam/option.{type Option, None, Some, from_result, then}
import gleam/result.{map_error, replace_error, try}

/// A connection to PostgreSQL: a pool, or the one connection that a
/// transaction or `with_connection` holds. Every query function takes it.
pub opaque type Connection {
  /// Each call holds a connection of the pool for its run. The pool
  /// carries the settings, so a handle made from a name has them too.
  /// `added_interceptors` run after the interceptors of the config.
  Pooled(pool: Pool(Settings), added_interceptors: List(Interceptor))
  /// One connection, held for a callback.
  OneConnection(held: HeldConnection, transaction_level: TransactionLevel)
  /// The connection of a recorder in playback mode, with no database:
  /// after the interceptors, the replay answers each request.
  Replayed(
    replay: Replay,
    interceptors: List(Interceptor),
    secrets: Secrets,
    recorder: Recorder,
  )
}

/// The settings that each call on a pool needs. The pool carries them.
pub opaque type Settings {
  Settings(
    host: String,
    port: Int,
    /// The deadline of each request of a query: the query timeout of the
    /// config, or `Unbounded` for `NoTimeout`.
    query_deadline: RequestDeadline,
    checkout_timeout_milliseconds: Int,
    interceptors: List(Interceptor),
    /// The interceptors that run after all others, also after the
    /// interceptors that `with_interceptor` adds: the interceptor of a
    /// recorder in record mode.
    lowest_interceptors: List(Interceptor),
    secrets: Secrets,
    /// The recorder of the pool, which `stop` stops.
    recorder: Option(Recorder),
    /// What answers each request of a pool with no database: the replay of
    /// a recorder in playback mode under a supervisor.
    replay: Option(Replay),
  )
}

/// One connection, held for a callback: what answers its requests, and
/// the interceptors that each request goes through first.
pub opaque type HeldConnection {
  HeldConnection(session: Session, interceptors: List(Interceptor))
}

/// What answers the requests of a held connection.
pub opaque type Session {
  /// A connection of a pool, with the settings of the pool.
  DatabaseSession(
    connection: connection_call.Connection(String),
    catalog: Catalog,
    settings: Settings,
  )
  /// A connection with no database.
  ReplaySession(replay: Replay, secrets: Secrets)
}

pub opaque type TransactionLevel {
  /// No transaction is open on the connection.
  NoTransaction
  /// A transaction is open, inside `savepoints` savepoints of nested
  /// transactions.
  InTransaction(savepoints: Int)
}

/// Where a connection is, for a transaction that starts on it.
pub type Placement {
  /// Not held yet: a pool, or a connection with no database.
  NotHeld
  /// Held, with no transaction open.
  HeldOutsideTransaction(held: HeldConnection)
  /// Held, with a transaction open inside `savepoints` savepoints.
  HeldInsideTransaction(held: HeldConnection, savepoints: Int)
}

// The error with the text secrets of the connection replaced in its SQL.
// When no pool runs under the name of a connection, its secrets are not
// known, so the error keeps no SQL.
pub fn secret_free_error(
  failed: Error(PostgresError),
  connection: Connection,
) -> Error(PostgresError) {
  let secret_free_sql = case get_connection_secrets(connection) {
    Ok(known) -> option.map(_, secrets.apply_text_replacements(known, _))
    Error(PoolNotRunning) -> remove_sql
  }
  map_cause(failed, remove_cause_sql(_, secret_free_sql))
}

// The interceptors of a held connection, then its lowest interceptors.
pub fn get_chain_of(held: HeldConnection) -> List(Interceptor) {
  case held.session {
    DatabaseSession(settings:, ..) ->
      append(held.interceptors, settings.lowest_interceptors)
    ReplaySession(..) -> held.interceptors
  }
}

pub fn lowest_layer(held: HeldConnection) -> LowestLayer {
  case held.session {
    DatabaseSession(connection:, catalog:, settings:) ->
      DatabaseLayer(driver_executor.executor(
        catalog,
        settings.secrets,
        settings.query_deadline,
        connection,
      ))
    ReplaySession(replay:, ..) -> AnsweringLayer(replay.answer)
  }
}

pub fn copy_from_end(request: Request, held: HeldConnection) -> Outcome {
  case held.session {
    DatabaseSession(connection:, catalog:, settings:) ->
      copy_from_database(
        request,
        catalog,
        settings.secrets,
        settings.query_deadline,
        connection,
      )
    ReplaySession(replay:, ..) -> replay.answer(request)
  }
}

pub fn copy_to_end(request: Request, held: HeldConnection) -> Outcome {
  case held.session {
    DatabaseSession(connection:, catalog:, settings:) ->
      copy_to_database(
        request,
        catalog,
        settings.secrets,
        settings.query_deadline,
        connection,
      )
    ReplaySession(replay:, ..) -> replay.answer(request)
  }
}

/// Holds one connection for the callback: a connection of the pool, or
/// the connection that is held already. The error is why the pool gave no
/// connection.
pub fn hold(
  connection: Connection,
  run callback: fn(HeldConnection) -> a,
) -> Result(a, Reason) {
  case connection {
    Pooled(pool:, added_interceptors:) ->
      run_pooled_hold(pool, added_interceptors, callback)
    OneConnection(held:, transaction_level: _) -> Ok(callback(held))
    Replayed(replay:, interceptors:, secrets: replay_secrets, ..) ->
      Ok(
        callback(HeldConnection(
          session: ReplaySession(replay:, secrets: replay_secrets),
          interceptors:,
        )),
      )
  }
}

// Runs a `run_sql` call through the interceptors, and gives the result of each
// of its statements.
pub fn run_held_sql(
  held: HeldConnection,
  sql: String,
) -> Result(List(CommandResult), Error(PostgresError)) {
  run_held_sql_with_postgres_error(held, sql)
  |> map_error(postgres_error_to_dream_error)
}

// Runs a `run_sql` call, and gives its failure as the PostgresError itself, for a
// caller that keeps it whole, such as the rollback of a transaction.
pub fn run_held_sql_with_postgres_error(
  held: HeldConnection,
  sql: String,
) -> Result(List(CommandResult), PostgresError) {
  intercept(
    get_chain_of(held),
    Request(sql:, name: None, parameters: [], kind: Sql),
    sql_answer_from_session(held.session, _),
  )
  |> try(create_sql_answer)
  |> map_error(fn(reason) {
    error.PostgresError(query_name: None, sql: Some(sql), reason:)
  })
}

/// The settings of a pool, with the interceptors that run after all others
/// and, for a pool with no database, the replay that answers each request.
pub fn new_settings(
  host host: String,
  port port: Int,
  query_deadline query_deadline: RequestDeadline,
  checkout_timeout_milliseconds checkout_timeout_milliseconds: Int,
  interceptors interceptors: List(Interceptor),
  lowest_interceptors lowest_interceptors: List(Interceptor),
  secrets secrets: Secrets,
  recorder recorder: Option(Recorder),
  replay replay: Option(Replay),
) -> Settings {
  Settings(
    host:,
    port:,
    query_deadline:,
    checkout_timeout_milliseconds:,
    interceptors:,
    lowest_interceptors:,
    secrets:,
    recorder:,
    replay:,
  )
}

/// The host of the server of the settings.
pub fn get_host(settings: Settings) -> String {
  settings.host
}

/// The port of the server of the settings.
pub fn get_port(settings: Settings) -> Int {
  settings.port
}

/// The deadline of each request of a query, in the settings.
pub fn get_query_deadline(settings: Settings) -> RequestDeadline {
  settings.query_deadline
}

/// The connection of a pool, with no added interceptor.
pub fn pooled(pool: Pool(Settings)) -> Connection {
  Pooled(pool, added_interceptors: [])
}

/// The connection of a recorder in playback mode, with no database. It has
/// the interceptors and the secrets of the settings.
pub fn replayed(
  settings: Settings,
  replay: Replay,
  test_recorder: Recorder,
) -> Connection {
  Replayed(
    replay:,
    interceptors: settings.interceptors,
    secrets: settings.secrets,
    recorder: test_recorder,
  )
}

/// The connection of a transaction that is open on the held connection,
/// inside `savepoints` savepoints of nested transactions.
pub fn create_transaction_connection(
  held: HeldConnection,
  savepoints: Int,
) -> Connection {
  OneConnection(held, InTransaction(savepoints:))
}

/// Where the connection is.
pub fn placement(connection: Connection) -> Placement {
  case connection {
    Pooled(..) | Replayed(..) -> NotHeld
    OneConnection(held:, transaction_level: NoTransaction) ->
      HeldOutsideTransaction(held:)
    OneConnection(held:, transaction_level: InTransaction(savepoints:)) ->
      HeldInsideTransaction(held:, savepoints:)
  }
}

/// The report of the statement that failed the open transaction of the held
/// connection: from the state of the connection, or from the replay.
pub fn get_failed_statement(
  held: HeldConnection,
) -> Result(Option(ServerError), Reason) {
  case held.session {
    DatabaseSession(connection:, ..) ->
      get_abort_reason(connection)
      |> result.map(option.map(_, report_to_server_error))
      |> map_error(create_connection_state_error_reason)
    ReplaySession(replay:, ..) -> replay.aborted_by()
  }
}

/// Stops the pool and closes its connections, then stops the recorder of
/// the config, if any. A held connection belongs to its pool, so stopping
/// one does nothing.
pub fn stop(connection: Connection) -> Nil {
  case connection {
    Pooled(pool:, added_interceptors: _) -> stop_recording_pool(pool)
    OneConnection(..) -> Nil
    Replayed(recorder: test_recorder, ..) -> recorder.stop(test_recorder)
  }
}

/// The connection with an interceptor added after its other interceptors.
/// The connection that was given does not change.
pub fn add_interceptor(
  added_interceptor: Interceptor,
  connection: Connection,
) -> Connection {
  case connection {
    Pooled(pool:, added_interceptors:) ->
      Pooled(
        pool:,
        added_interceptors: append(added_interceptors, [added_interceptor]),
      )
    OneConnection(held:, transaction_level:) ->
      OneConnection(
        held: HeldConnection(
          ..held,
          interceptors: append(held.interceptors, [added_interceptor]),
        ),
        transaction_level:,
      )
    Replayed(interceptors:, ..) ->
      Replayed(
        ..connection,
        interceptors: append(interceptors, [added_interceptor]),
      )
  }
}

/// Holds one connection for the callback, which gets it as a connection with
/// no transaction open. On a connection that is held already, the callback
/// gets that connection.
pub fn run_with_hold(
  connection: Connection,
  run callback: fn(Connection) -> a,
) -> Result(a, Error(PostgresError)) {
  case connection {
    Pooled(..) | Replayed(..) ->
      hold(connection, run: fn(held) {
        callback(OneConnection(held, NoTransaction))
      })
      |> map_error(failure(None, None, _))
    OneConnection(..) -> Ok(callback(connection))
  }
}

fn get_connection_secrets(
  connection: Connection,
) -> Result(Secrets, PoolNotRunning) {
  case connection {
    Pooled(pool:, ..) ->
      attachment(pool)
      |> result.map(get_secrets)
    OneConnection(held:, ..) -> Ok(session_secrets(held.session))
    Replayed(secrets: replay_secrets, ..) -> Ok(replay_secrets)
  }
}

fn session_secrets(session: Session) -> Secrets {
  case session {
    DatabaseSession(settings:, ..) -> settings.secrets
    ReplaySession(secrets: replay_secrets, ..) -> replay_secrets
  }
}

// The settings and the catalog are read from the pool one time for each
// call. Both fail only when no pool runs. The interceptors that were added
// to the connection run after the interceptors of the config.
fn run_pooled_hold(
  pool: Pool(Settings),
  added_interceptors: List(Interceptor),
  callback: fn(HeldConnection) -> a,
) -> Result(a, Reason) {
  use selected <- try(get_selection(pool) |> replace_error(PoolStopped))
  let settings = selected.settings
  let interceptors = append(settings.interceptors, added_interceptors)
  case settings.replay {
    Some(replay) ->
      Ok(
        callback(HeldConnection(
          session: ReplaySession(replay:, secrets: settings.secrets),
          interceptors:,
        )),
      )
    None -> run_database_hold(pool, selected, interceptors, callback)
  }
}

// Holds a connection of a pool that has a database.
fn run_database_hold(
  pool: Pool(Settings),
  selected: Selection(Settings),
  interceptors: List(Interceptor),
  callback: fn(HeldConnection) -> a,
) -> Result(a, Reason) {
  let settings = selected.settings
  pool_holds.hold(
    pool,
    selected.manager,
    settings.checkout_timeout_milliseconds,
    fn(held_connection) {
      callback(HeldConnection(
        session: DatabaseSession(
          connection: held_connection,
          catalog: selected.catalog,
          settings:,
        ),
        interceptors:,
      ))
    },
  )
  |> map_error(create_checkout_error_reason(_, settings.host, settings.port))
}

// The end of the chain of a `run_sql` call: runs its SQL on the connection, or
// gives the answer of the replay.
fn sql_answer_from_session(session: Session, request: Request) -> Outcome {
  case session {
    DatabaseSession(connection:, catalog: _, settings:) ->
      run_simple_query(
        simple_statement(request.sql, settings.secrets),
        settings.query_deadline,
        connection,
      )
      |> result.map(create_session_answer)
      |> map_error(create_simple_query_error_reason)
    ReplaySession(replay:, ..) -> replay.answer(request)
  }
}

// A simple query carries its values in the SQL. Only attach caller-redacted
// text to a span when a configured replacement changed the statement.
// The original text always goes to PostgreSQL.
fn simple_statement(sql, secrets) {
  let original = statement(sql)
  let redacted = secrets.apply_text_replacements(secrets, sql)
  case redacted == sql {
    True -> original
    False -> set_span_text(original, redacted)
  }
}

fn create_sql_answer(answer: Answer) -> Result(List(CommandResult), Reason) {
  case answer {
    SqlAnswer(results:) -> Ok(results)
    StatementAnswer(..) | CopyFromAnswer(..) | CopyToAnswer(..) ->
      Error(InterceptorFailed(
        reason: "an interceptor answered a `run_sql` call with the answer of another kind of request",
      ))
  }
}

fn stop_recorder(pool_recorder: Option(Recorder)) -> Nil {
  case pool_recorder {
    Some(test_recorder) -> recorder.stop(test_recorder)
    None -> Nil
  }
}

fn remove_sql(_sql) {
  None
}

fn remove_cause_sql(cause: PostgresError, secret_free_sql) {
  error.PostgresError(..cause, sql: secret_free_sql(cause.sql))
}

fn get_active_recorder(settings: Settings) {
  settings.recorder
}

fn get_secrets(settings: Settings) {
  settings.secrets
}

fn get_command_result(outcome: outcome.Outcome(String)) {
  outcome.result
}

fn create_session_answer(outcomes) {
  SqlAnswer(results: list.map(outcomes, get_command_result))
}

fn stop_recording_pool(pool: Pool(Settings)) {
  let pool_recorder =
    attachment(pool)
    |> from_result
    |> then(get_active_recorder)
  driver_pool.stop(pool, 5000)
  stop_recorder(pool_recorder)
}
