//// The pool of connections: start it, or run it under a supervisor, reach
//// it by a name, stop it, hold one connection for a callback, and add an
//// interceptor to one call.

import dream_errors.{type Error}
import dream_postgres/config.{
  type Config, create_pool_config, get_connection_count, pool_settings,
  recorder_attachment, validate_times,
}
import dream_postgres/error.{type PostgresError}
import dream_postgres/interceptor.{type Interceptor}
import dream_postgres/internal/driver/pool.{
  create_from_name, start, supervised, supervised_without_database,
}
import dream_postgres/internal/driver/pool/pool_message.{
  type Pool, type PoolMessage,
}
import dream_postgres/internal/pool/connection_state.{
  type Settings, add_interceptor, pooled, replayed, run_with_hold, stop,
}
import dream_postgres/internal/query/driver_executor.{create_pool_start_failure}
import dream_postgres/recorder.{NoPool, PlainPool, RecordingPool}
import gleam/erlang/process.{type Name, new_name}
import gleam/option.{None, Some}
import gleam/otp/supervision.{type ChildSpecification, map_data}
import gleam/result.{map, map_error, try}

/// A connection to PostgreSQL: a pool, or the one connection that a
/// transaction or `run_with_connection` holds. Every query function takes it.
pub opaque type Connection {
  Connection(hidden: connection_state.Connection)
}

/// The name of a pool that runs under a supervisor. Make it one time when
/// the program starts, with `create_pool_name("database")`: each name is
/// an atom.
pub opaque type PoolName {
  PoolName(hidden: Name(PoolMessage(Settings)))
}

/// The hidden connection inside the connection, for the modules of this
/// package.
@internal
pub fn connection_to_hidden(
  connection: Connection,
) -> connection_state.Connection {
  connection.hidden
}

/// The connection of a hidden connection, for the modules of this package.
@internal
pub fn hidden_to_connection(hidden: connection_state.Connection) -> Connection {
  Connection(hidden:)
}

/// Checks the config and starts the pool, linked to the calling process.
/// The connections connect in the background: a server that does not
/// answer shows as an error of the first query. For a pool under a
/// supervisor, use `create_pool_child`.
///
/// ### Start a pool <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/connect.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/config.{
///   TlsOff, database, default_config, host, password, port, set_pool_size, tls,
///   user,
/// }
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection, start_pool}
///
/// /// Starts a pool of 4 connections to the database `dream_test` on this
/// /// machine. The local test server has no certificate, so TLS is off.
/// pub fn connect(port_number: Int) -> Result(Connection, Error(PostgresError)) {
///   default_config()
///   |> host("localhost")
///   |> port(port_number)
///   |> database("dream_test")
///   |> user("dream")
///   |> password("dream")
///   |> set_pool_size(4)
///   |> tls(TlsOff)
///   |> start_pool
/// }
/// ```
pub fn start_pool(config: Config) -> Result(Connection, Error(PostgresError)) {
  use _checked <- try(validate_times(config))
  let settings = pool_settings(config, [], None)
  start_attached_pool(config, settings)
}

/// A new pool name, made from the prefix and a unique number. Each name is
/// an atom, and the Erlang VM never frees an atom, so make it one time when
/// the program starts.
///
/// ### Allocate service names once at startup and build the handles clients keep <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/service_handles.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/listener.{
///   type Listener, create_listener_name, named_listener,
/// }
/// import dream_postgres/pool.{
///   type Connection, create_named_connection, create_pool_name,
/// }
///
/// /// Allocate service names once at startup and build the handles clients keep.
/// pub fn create_handles() -> #(Connection, Listener) {
///   #(
///     create_named_connection(create_pool_name("orders")),
///     named_listener(create_listener_name("changes")),
///   )
/// }
/// ```
pub fn create_pool_name(prefix: String) -> PoolName {
  new_name(prefix)
  |> PoolName
}

/// The child specification of a pool under the app's supervisor, under
/// the name. After a restart the new pool takes the same name, so a
/// `create_named_connection` of it keeps working. The config is checked here,
/// so a wrong config is an error before the supervisor starts.
///
/// ### Start a pool under a supervisor <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/supervised_pool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/codec.{text}
/// import dream_postgres/config.{type Config}
/// import dream_postgres/error.{type PostgresError, format_error}
/// import dream_postgres/pool.{
///   type PoolName, create_named_connection, create_pool_child,
/// }
/// import dream_postgres/query.{one, query}
/// import dream_postgres/row.{single}
/// import gleam/otp/actor.{type Started}
/// import gleam/otp/static_supervisor.{type Supervisor, OneForOne, add, new, start}
/// import gleam/result.{map_error, replace_error, try}
///
/// /// Starts the app's supervisor with the pool under it. The pool runs
/// /// under `pool_name`, also after a restart.
/// pub fn start_supervisor(
///   config: Config,
///   pool_name: PoolName,
/// ) -> Result(Started(Supervisor), String) {
///   use pool_child <- try(
///     create_pool_child(config, name: pool_name)
///     |> map_error(format_error),
///   )
///   new(OneForOne)
///   |> add(pool_child)
///   |> start
///   |> replace_error("the supervisor did not start")
/// }
///
/// /// Any process can reach the pool by its name.
/// pub fn current_database(
///   pool_name: PoolName,
/// ) -> Result(String, Error(PostgresError)) {
///   "SELECT current_database()"
///   |> query
///   |> one(single(text), create_named_connection(pool_name))
/// }
/// ```
pub fn create_pool_child(
  config: Config,
  name name: PoolName,
) -> Result(ChildSpecification(Connection), Error(PostgresError)) {
  use _checked <- try(validate_times(config))
  create_attached_child(config, name)
  |> map(map_data(_, create_pooled_connection))
}

/// The connection of the pool that runs under the name. It holds only the
/// name, so it stays valid when the supervisor restarts the pool. While
/// no pool runs under the name, each call fails with `PoolStopped`.
/// A checkout already using the old settings cannot borrow a session
/// from a replacement pool. It fails with `PoolStopped` for a live replacement
/// or `PoolHasNoDatabase` for playback. A fresh call uses the new settings.
///
/// ### Allocate service names once at startup and build the handles clients keep <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/service_handles.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/listener.{
///   type Listener, create_listener_name, named_listener,
/// }
/// import dream_postgres/pool.{
///   type Connection, create_named_connection, create_pool_name,
/// }
///
/// /// Allocate service names once at startup and build the handles clients keep.
/// pub fn create_handles() -> #(Connection, Listener) {
///   #(
///     create_named_connection(create_pool_name("orders")),
///     named_listener(create_listener_name("changes")),
///   )
/// }
/// ```
pub fn create_named_connection(name: PoolName) -> Connection {
  name.hidden
  |> create_from_name
  |> create_pooled_connection
}

/// Stops the pool and closes its connections, then stops the recorder of
/// the config, if any. The holds that run get at most 5 seconds to
/// finish. A held connection belongs to its pool, so `stop_pool` of one does
/// nothing.
///
/// ### Connect the code under test to its recording <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/run_create_api_key.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/config.{type Config, record}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{start_pool, stop_pool}
/// import dream_postgres/recorder.{type Recorder}
/// import gleam/result.{try}
/// import snippets/app_config.{app_config}
/// import snippets/create_api_key.{type ApiKey, create_api_key}
/// import snippets/with_api_keys_table.{with_api_keys_table}
///
/// /// One run of the test: in `Record` mode on the database of the app
/// /// config, in `Playback` mode on the recording alone.
/// pub fn run_create_api_key(
///   config: Config,
///   test_recorder: Recorder,
///   owner: Int,
/// ) -> Result(ApiKey, Error(PostgresError)) {
///   use connection <- try(
///     app_config(config)
///     |> record(test_recorder)
///     |> start_pool,
///   )
///   let created =
///     with_api_keys_table(connection, run: create_api_key(owner, "s3cret", _))
///   stop_pool(connection)
///   created
/// }
/// ```
pub fn stop_pool(connection: Connection) -> Nil {
  stop(connection.hidden)
}

/// The connection with an interceptor added after its other interceptors.
/// Each query and `run_sql` call on the new connection, also in a transaction,
/// goes through it. The connection that was given does not change. For an
/// interceptor of every connection of a pool, use `intercept` on the
/// config.
///
/// ### Add an interceptor to one call <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/tagged_query.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/codec.{text}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection, add_connection_interceptor}
/// import dream_postgres/query.{one, query}
/// import dream_postgres/row.{single}
/// import snippets/request_tagging.{tag_with_app_name}
///
/// /// The SQL text that the server runs, with the tag in front of it.
/// pub fn current_sql(
///   connection: Connection,
/// ) -> Result(String, Error(PostgresError)) {
///   query("SELECT current_query()")
///   |> one(
///     single(text),
///     add_connection_interceptor(connection, using: tag_with_app_name),
///   )
/// }
/// ```
pub fn add_connection_interceptor(
  connection: Connection,
  using added_interceptor: Interceptor,
) -> Connection {
  add_interceptor(added_interceptor, connection.hidden)
  |> Connection
}

/// Holds one connection of the pool for the callback, so that each call
/// in it runs on the same connection: for example a temporary table and
/// the queries on it. On a connection that is held already, the callback
/// gets that connection. A transaction that the callback leaves open is
/// rolled back when the hold ends. If the callback raises, the pool takes
/// the connection back and the original exception continues to the caller.
///
/// ### Hold one connection with a temporary table <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/with_api_keys_table.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection, run_with_connection}
/// import dream_postgres/query.{run_sql}
/// import gleam/result.{flatten, try}
///
/// /// Runs the work on one connection that has a temporary table `api_keys`,
/// /// so the test leaves no table on the server.
/// pub fn with_api_keys_table(
///   connection: Connection,
///   run work: fn(Connection) -> Result(a, Error(PostgresError)),
/// ) -> Result(a, Error(PostgresError)) {
///   {
///     use held <- run_with_connection(connection)
///     use Nil <- try(run_sql(
///       "CREATE TEMPORARY TABLE api_keys (
///   id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
///   owner int4 NOT NULL,
///   token text NOT NULL,
///   password_hash text NOT NULL,
///   created_at timestamptz NOT NULL DEFAULT now()
/// )",
///       held,
///     ))
///     work(held)
///   }
///   |> flatten
/// }
/// ```
pub fn run_with_connection(
  connection: Connection,
  run callback: fn(Connection) -> a,
) -> Result(a, Error(PostgresError)) {
  run_with_hold(connection.hidden, run: call_with_connection(_, run: callback))
}

fn start_driver_pool(
  config: Config,
  lowest_interceptors: List(Interceptor),
) -> Result(Connection, Error(PostgresError)) {
  use checked <- try(create_pool_config(config, lowest_interceptors, None))
  start(checked, get_connection_count(config))
  |> map(pooled)
  |> map(Connection)
  |> map_error(create_pool_start_failure)
}

/// The connection of a pool that the driver started.
fn create_pooled_connection(pool: Pool(Settings)) -> Connection {
  pool
  |> pooled
  |> Connection
}

/// Calls the callback with the public connection of a hidden one.
fn call_with_connection(
  hidden: connection_state.Connection,
  run callback: fn(Connection) -> a,
) -> a {
  callback(Connection(hidden))
}

fn start_attached_pool(config: Config, settings: Settings) {
  case recorder_attachment(config) {
    RecordingPool(interceptor:) -> start_driver_pool(config, [interceptor])
    PlainPool -> start_driver_pool(config, [])
    NoPool(replay:, recorder: test_recorder) ->
      Ok(Connection(replayed(settings, replay, test_recorder)))
  }
}

fn create_attached_child(config: Config, name: PoolName) {
  case recorder_attachment(config) {
    RecordingPool(interceptor:) ->
      create_pool_config(config, [interceptor], None)
      |> map(supervised(_, get_connection_count(config), name.hidden))
    PlainPool ->
      create_pool_config(config, [], None)
      |> map(supervised(_, get_connection_count(config), name.hidden))
    NoPool(replay:, ..) ->
      create_pool_config(config, [], Some(replay))
      |> map(supervised_without_database(_, name.hidden))
  }
}
