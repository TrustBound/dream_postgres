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
import dream_postgres/internal/error/failure.{create_queryless_failure}
import dream_postgres/internal/pool/connection_state.{
  type Settings, add_interceptor, pooled, replayed, run_with_hold, stop,
}
import dream_postgres/internal/query/driver_executor.{start_error_reason}
import dream_postgres/recorder.{NoPool, PlainPool, RecordingPool}
import gleam/erlang/process.{type Name, new_name}
import gleam/option.{None, Some}
import gleam/otp/supervision.{type ChildSpecification, map_data}
import gleam/result.{map, map_error, try}

/// A connection to PostgreSQL: a pool, or the one connection that a
/// transaction or `with_connection` holds. Every query function takes it.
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
/// supervisor, use `supervised_pool`.
pub fn start_pool(config: Config) -> Result(Connection, Error(PostgresError)) {
  use _checked <- try(validate_times(config))
  let settings = pool_settings(config, [], None)
  start_attached_pool(config, settings)
}

/// A new pool name, made from the prefix and a unique number. Each name is
/// an atom, and the Erlang VM never frees an atom, so make it one time when
/// the program starts.
pub fn create_pool_name(prefix: String) -> PoolName {
  new_name(prefix)
  |> PoolName
}

/// The process name inside the pool name, for the modules of this package.
@internal
pub fn pool_name_to_hidden(name: PoolName) -> Name(PoolMessage(Settings)) {
  name.hidden
}

/// The child specification of a pool under the app's supervisor, under
/// the name. After a restart the new pool takes the same name, so a
/// `named_connection` of it keeps working. The config is checked here,
/// so a wrong config is an error before the supervisor starts.
///
/// ### Start a pool under a supervisor <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/supervised_pool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/codec.{text}
/// import dream_postgres/config.{type Config}
/// import dream_postgres/error.{type PostgresError, describe_error}
/// import dream_postgres/pool.{type PoolName, named_connection, supervised_pool}
/// import dream_postgres/query.{one, query}
/// import dream_postgres/row.{single}
/// import gleam/otp/actor
/// import gleam/otp/static_supervisor.{type Supervisor}
/// import gleam/result
///
/// /// Starts the app's supervisor with the pool under it. The pool runs
/// /// under `pool_name`, also after a restart.
/// pub fn start_supervisor(
///   config: Config,
///   pool_name: PoolName,
/// ) -> Result(actor.Started(Supervisor), String) {
///   use pool_child <- result.try(
///     supervised_pool(config, name: pool_name)
///     |> result.map_error(describe_error),
///   )
///   static_supervisor.new(static_supervisor.OneForOne)
///   |> static_supervisor.add(pool_child)
///   |> static_supervisor.start
///   |> result.replace_error("the supervisor did not start")
/// }
///
/// /// Any process can reach the pool by its name.
/// pub fn current_database(
///   pool_name: PoolName,
/// ) -> Result(String, Error(PostgresError)) {
///   "SELECT current_database()"
///   |> query
///   |> one(single(text), named_connection(pool_name))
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
pub fn create_named_connection(name: PoolName) -> Connection {
  name.hidden
  |> create_from_name
  |> create_pooled_connection
}

/// Stops the pool and closes its connections, then stops the recorder of
/// the config, if any. The holds that run get at most 5 seconds to
/// finish. A held connection belongs to its pool, so `stop_pool` of one does
/// nothing.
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
/// import dream_postgres/pool.{type Connection, with_interceptor}
/// import dream_postgres/query.{one, query}
/// import dream_postgres/row.{single}
/// import snippets/request_tagging.{tag_with_app_name}
///
/// /// The SQL text that the server runs, with the tag in front of it.
/// pub fn current_sql(
///   connection: Connection,
/// ) -> Result(String, Error(PostgresError)) {
///   query("SELECT current_query()")
///   |> one(single(text), with_interceptor(connection, tag_with_app_name))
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
/// rolled back when the hold ends.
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
  |> map_error(create_start_failure)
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

fn create_start_failure(start_error) {
  create_queryless_failure(start_error_reason(start_error))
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
