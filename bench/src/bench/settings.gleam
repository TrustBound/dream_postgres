//// The bench server of bench/docker-compose.yml, and the settings of both
//// stacks for it.

import dream_postgres/driver/connection.{
  type ConnectionConfig, type ConnectionEvent, Backoff, CacheStatements,
  ConnectionConfig, full_jitter,
}
import dream_postgres/driver/login.{type ConfigError, PreferChannelBinding}
import dream_postgres/driver/message.{Protocol30}
import dream_postgres/driver/sink.{type Sink}
import dream_postgres/driver/statement_cache.{default_limit}
import dream_postgres/driver/transport.{
  type AddressError, NoTls, TransportConfig, address,
}
import gleam/erlang/process.{type Name}
import gleam/option.{type Option, None, Some}
import gleam/result.{map_error, try}
import pog.{type Config, type Message}

/// Where the bench server listens, and who logs in.
pub type ServerSettings {
  ServerSettings(
    host: String,
    port: Int,
    user: String,
    password: String,
    database: String,
  )
}

/// Why the settings of the new stack could not be made.
pub type SettingsError {
  AddressRefused(error: AddressError)
  LoginSettingsRefused(error: ConfigError)
}

/// The server of the service `bench-postgres` in bench/docker-compose.yml.
///
/// ## Returns
///
/// localhost, port 5450, user `bench`, database `bench`.
pub fn bench_server() -> ServerSettings {
  ServerSettings(
    host: "127.0.0.1",
    port: 5450,
    user: "bench",
    password: "bench",
    database: "bench",
  )
}

/// The settings of one connection of the new stack.
///
/// ## Parameters
///
/// - `server`: the server
/// - `application_name`: the `application_name` of the session, so the
///   soak can find the sessions of the stack in `pg_stat_activity`
/// - `events`: where the connection tells of each loss and reconnect
///
/// ## Returns
///
/// - `Ok(ConnectionConfig)`: plain TCP, a setup timeout of 5 seconds, a
///   reconnect backoff of 100 milliseconds to 5 seconds with full jitter, and a cache of
///   the driver's default size
/// - `Error(SettingsError)`: the address or the login settings are not
///   valid
pub fn connection_config(
  server: ServerSettings,
  application_name: String,
  events: Option(Sink(ConnectionEvent)),
) -> Result(ConnectionConfig, SettingsError) {
  use server_address <- try(
    address(server.host, server.port) |> map_error(AddressRefused),
  )
  use login_config <- try(
    login.new(
      user: server.user,
      database: server.database,
      password: login.password(server.password),
      parameters: [#("application_name", application_name)],
      channel_binding: PreferChannelBinding,
      protocol_version: Protocol30,
    )
    |> map_error(LoginSettingsRefused),
  )
  Ok(ConnectionConfig(
    transport: TransportConfig(server_address, NoTls, 5000, 5000),
    login: login_config,
    setup_timeout_milliseconds: 5000,
    cancel_timeout_milliseconds: 2000,
    reconnect: Backoff(100, 5000, full_jitter),
    events:,
    notifications: None,
    notices: None,
    statements: CacheStatements(default_limit),
  ))
}

/// The settings of a pool of the old stack.
///
/// ## Parameters
///
/// - `server`: the server
/// - `pool_name`: the name of the pgo pool
/// - `pool_size`: the number of connections
/// - `application_name`: the `application_name` of the sessions
///
/// ## Returns
///
/// The settings of pog, with its defaults for the queue.
pub fn pog_config(
  server: ServerSettings,
  pool_name: Name(Message),
  pool_size: Int,
  application_name: String,
) -> Config {
  pog.default_config(pool_name:)
  |> pog.host(server.host)
  |> pog.port(server.port)
  |> pog.database(server.database)
  |> pog.user(server.user)
  |> pog.password(Some(server.password))
  |> pog.pool_size(pool_size)
  |> pog.connection_parameter(name: "application_name", value: application_name)
}
