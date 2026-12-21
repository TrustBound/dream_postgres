//// The config of a pool: the server, the login, the sizes and times of the
//// pool, TLS, the statement cache, the interceptors, the secrets, a
//// recorder, and the subjects for notices and pool events. Build one with
//// `default_config` and the functions that set one field each, then give it
//// to `pool.start_pool` or `pool.create_pool_child`.

import dream_errors.{type Error}
import dream_postgres/codec.{type Codec}
import dream_postgres/error.{
  type ConfigFault, type PostgresError, type Severity, InvalidCancelTimeout,
  InvalidCheckoutTimeout, InvalidConfig, InvalidConnectTimeout,
  InvalidQueryTimeout, InvalidReconnectDelays, InvalidReturnRollbackTimeout,
  InvalidSetupTimeout, InvalidStatementCacheLimit,
}
import dream_postgres/internal/error/report.{parse_severity}

import dream_postgres/interceptor.{type Interceptor}
import dream_postgres/internal/driver/connection/backoff.{Backoff}
import dream_postgres/internal/driver/connection/settings.{
  type ConnectionConfig, type StatementCaching, ConnectionConfig,
  UnnamedStatements,
} as connection_settings
import dream_postgres/internal/driver/deadline.{
  type RequestDeadline, Unbounded, Within,
}
import dream_postgres/internal/driver/login/login_config
import dream_postgres/internal/driver/message.{type ServerReport, ServerReport}
import dream_postgres/internal/driver/pool/pool_event
import dream_postgres/internal/driver/pool/pool_settings.{
  type PoolConfig, validate_health_check_interval,
}
import dream_postgres/internal/driver/session_text.{
  type SessionText, server_encoded_text, utf8_text,
}
import dream_postgres/internal/driver/sink.{to}
import dream_postgres/internal/driver/transport.{
  type Address, type TlsNegotiation, DirectNegotiation, NoTls,
  PostgresNegotiation, PreferTls, RequireTls, TransportConfig,
}
import dream_postgres/internal/error/failure.{create_queryless_failure, failure}
import dream_postgres/internal/pool/connection_state.{
  type Settings, new_settings,
}
import dream_postgres/internal/query/driver_executor.{
  address_fault, create_checkout_error_reason, create_connect_failure,
  create_connection_end_reason, create_pool_start_failure, login_config_fault,
}
import dream_postgres/internal/recorder/replay.{type Replay}
import dream_postgres/internal/recorder/secrets.{
  type Secrets, column, secrets, text,
}
import dream_postgres/reconnect.{type ReconnectStep, get_jitter_delay}
import dream_postgres/recorder.{type Attachment, type Recorder, PlainPool}
import dream_postgres/sql_state.{type SqlState, parse_sql_state}
import gleam/erlang/process.{type Subject}
import gleam/function.{identity}
import gleam/list.{append}
import gleam/option.{type Option, None, Some, map, unwrap}
import gleam/result.{map_error, try}

/// The settings of a pool. Build one with `default_config` and the
/// functions that set one field each. The password is kept out of the
/// printed config. For logging, use `get_connection_settings` so that
/// other private values, such as text replacements, also stay out.
///
/// ### Start a pool of 15 connections <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/start_app_pool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/config.{
///   database, default_config, host, password, set_pool_size, user,
/// }
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection, start_pool}
///
/// pub fn start_app_pool(
///   app_password: String,
/// ) -> Result(Connection, Error(PostgresError)) {
///   default_config()
///   |> host("localhost")
///   |> database("app")
///   |> user("app")
///   |> password(app_password)
///   |> set_pool_size(15)
///   |> start_pool
/// }
/// ```
pub opaque type Config {
  Config(
    host: String,
    port: Int,
    database: String,
    user: String,
    password: login_config.Password,
    pool_size: Int,
    query_timeout: QueryTimeout,
    checkout_timeout_milliseconds: Int,
    interceptors: List(Interceptor),
    secrets: Secrets,
    recorder: Option(Recorder),
    reconnect_first_delay_milliseconds: Int,
    reconnect_longest_delay_milliseconds: Int,
    reconnect_strategy: fn(ReconnectStep) -> Int,
    tls: Tls,
    statement_cache: StatementCache,
    notices: Option(Subject(ServerNotice(String))),
    pool_events: Option(Subject(PoolEvent)),
    connect_timeout_milliseconds: Int,
    setup_timeout_milliseconds: Int,
    cancel_timeout_milliseconds: Int,
    health_check_interval_milliseconds: Int,
    return_rollback_timeout_milliseconds: Int,
  )
}

/// How long one query, or one command of a transaction, may take.
pub type QueryTimeout {
  /// The query has no client deadline: the client sets no timer and sends
  /// no cancel, and the call waits until the server answers or the
  /// connection ends. A timeout of the server, such as
  /// `statement_timeout`, still applies.
  NoTimeout
  /// The query must end within `milliseconds`. When the time passes, the
  /// client asks the server to cancel the query, and the call fails with
  /// the reason `QueryTimeout`.
  TimeoutAfter(milliseconds: Int)
}

/// How a connection uses TLS.
pub type Tls {
  /// No TLS: the connection is plain TCP. Use it only on a network that
  /// nobody else can read.
  TlsOff
  /// TLS when the server has it, and plain TCP when the server refuses
  /// it. The certificate of the server is not checked, so this keeps out
  /// a reader of the network, and not a server that pretends to be the
  /// right one.
  TlsPreferred
  /// TLS, or no connection. `check` says how the certificate of the
  /// server is checked. With `direct`, the connection starts TLS at once,
  /// as PostgreSQL 17 and later can, and does not ask the server first.
  TlsRequired(check: CertificateCheck, direct: Bool)
}

/// How a connection checks the certificate of the server.
pub type CertificateCheck {
  /// No check: any certificate is taken. Only the traffic is encrypted.
  NoCertificateCheck
  /// The certificate must come from one of the authorities.
  CheckAuthority(authorities: Authorities)
  /// The certificate must come from one of the authorities, and name the
  /// host of the config.
  CheckAuthorityAndHost(authorities: Authorities)
}

/// The certificate authorities that a connection trusts.
pub type Authorities {
  /// The authorities of the operating system.
  SystemAuthorities
  /// The authorities in a PEM file.
  AuthorityFile(path: String)
  /// The authorities as DER certificates.
  AuthorityCertificates(certificates: List(BitArray))
}

/// How each connection keeps its prepared statements.
pub type StatementCache {
  /// Each statement is prepared one time under a name, and runs again by
  /// that name. Each connection keeps at most `limit` statements, and
  /// closes the one used least recently to make space. A limit below 1 is
  /// `InvalidConfig` at `start_pool` and at `create_pool_child`, with the
  /// fault `InvalidStatementCacheLimit`. Use `NoStatementCache` to turn
  /// the cache off.
  CacheStatements(limit: Int)
  /// Each statement is prepared again for each run, with no name. Use it
  /// behind a pooler such as PgBouncer in transaction mode, where the next
  /// transaction can run on another server session.
  NoStatementCache
}

/// A notice of the server, such as a `NOTICE` or a `WARNING` that a
/// statement raised. It has the fields of `error.ServerError`.
///
/// `text` is the session's text type, the type of the notice's texts: a
/// `String` for every pool, and a `BitArray` for the connection of
/// `server_text`, which reads the server's own encoding as bytes.
pub type ServerNotice(text) {
  /// Carries a nonfatal message delivered while processing a request.
  ServerNotice(
    severity: Severity,
    sql_state: SqlState,
    message: text,
    detail: Option(text),
    hint: Option(text),
    /// A 1-based character position in the query text.
    position: Option(Int),
    internal_position: Option(Int),
    internal_query: Option(text),
    /// The call stack of the notice, for example the function that raised
    /// it.
    context: Option(text),
    schema: Option(text),
    table: Option(text),
    column: Option(text),
    data_type: Option(text),
    constraint: Option(text),
    file: Option(text),
    line: Option(Int),
    routine: Option(text),
    /// The severity in the server's language.
    localized_severity: text,
    /// Any field that this record does not name, with its type byte.
    other_fields: List(#(Int, text)),
  )
}

/// What the pool does with its connections. Each event names the slot of
/// the connection: its place in the pool, from 0.
pub type PoolEvent {
  /// The connection of the slot connected and logged in.
  Connected(slot: Int)
  /// The connection of the slot lost its session. It connects again.
  Disconnected(slot: Int, reason: Error(PostgresError))
  /// The connection of the slot connected and logged in again after a
  /// loss.
  Reconnected(slot: Int)
  /// A connect or a reconnect of the slot failed.
  ConnectFailed(slot: Int, error: Error(PostgresError))
  /// The pool stops the connection process of the slot, after a failed
  /// rollback or health check, or after the process exited, and starts a
  /// new one.
  Replacing(slot: Int)
  /// The connection of the slot is free for the next call.
  Free(slot: Int)
  /// A call found no free connection, and waits with `count` calls.
  Waiting(count: Int)
  /// A call holds the connection of the slot.
  Held(slot: Int)
  /// The call that held the connection of the slot ended.
  Returned(slot: Int)
  /// The pool gave a call no connection.
  Refused(error: Error(PostgresError))
  /// The pool started to stop.
  Stopping
}

/// The settings of a config that users set, to read back, log or check.
/// The password is not in it, so it is safe to log. The interceptors, the
/// recorder, the event subjects and the reconnect strategy are not in it:
/// they are behaviour, not settings.
pub type ConnectionSettings {
  /// Describes the server and login used to open a connection.
  ConnectionSettings(
    /// The host name or address of the server.
    host: String,
    /// The port of the server.
    port: Int,
    /// The database to connect to.
    database: String,
    /// The user to log in as.
    user: String,
    /// The number of connections of the pool.
    pool_size: Int,
    /// How long a query may run.
    query_timeout: QueryTimeout,
    /// How the connection uses TLS.
    tls: Tls,
    /// Whether connections keep their prepared statements.
    statement_cache: StatementCache,
    /// How long a connection may take to open.
    connect_timeout_milliseconds: Int,
    /// How long the login and setup of a new connection may take.
    setup_timeout_milliseconds: Int,
    /// How long a call may wait for a free connection.
    checkout_timeout_milliseconds: Int,
    /// How long a cancel request may take.
    cancel_timeout_milliseconds: Int,
    /// How long an idle connection waits between health checks.
    health_check_interval_milliseconds: Int,
    /// How long the ROLLBACK of a returned connection may take.
    return_rollback_timeout_milliseconds: Int,
    /// The delay before the first reconnect.
    reconnect_first_delay_milliseconds: Int,
    /// The longest delay between reconnects.
    reconnect_longest_delay_milliseconds: Int,
  )
}

/// The default config: host `localhost`, port 5432, database `postgres`,
/// user `postgres`, no password, 10 connections, 5 seconds for each query
/// and for each wait for a free connection, reconnects with full jitter
/// from 100 ms up to 10 seconds, TLS that checks the certificate of the
/// server against the authorities of the system and the host name, a
/// cache of 512 prepared statements on each connection, no subject for
/// notices or pool events, 5 seconds for each connect, 10 seconds for
/// each setup, 2 seconds for each cancel, 30 seconds between health
/// checks, and 5 seconds for the rollback when a call gives back a
/// connection.
///
/// ### Start a pool on a host <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/start_pool_on.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/config.{default_config, host}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection, start_pool}
///
/// pub fn start_pool_on(
///   server_host: String,
/// ) -> Result(Connection, Error(PostgresError)) {
///   default_config()
///   |> host(server_host)
///   |> start_pool
/// }
/// ```
pub fn default_config() -> Config {
  Config(
    host: "localhost",
    port: 5432,
    database: "postgres",
    user: "postgres",
    password: login_config.no_password(),
    pool_size: 10,
    query_timeout: TimeoutAfter(milliseconds: 5000),
    checkout_timeout_milliseconds: 5000,
    interceptors: [],
    secrets: secrets(),
    recorder: None,
    reconnect_first_delay_milliseconds: 100,
    reconnect_longest_delay_milliseconds: 10_000,
    reconnect_strategy: get_jitter_delay,
    tls: TlsRequired(
      check: CheckAuthorityAndHost(SystemAuthorities),
      direct: False,
    ),
    statement_cache: CacheStatements(limit: 512),
    notices: None,
    pool_events: None,
    connect_timeout_milliseconds: 5000,
    setup_timeout_milliseconds: 10_000,
    cancel_timeout_milliseconds: 2000,
    health_check_interval_milliseconds: 30_000,
    return_rollback_timeout_milliseconds: 5000,
  )
}

/// Sets the host name or the IP address of the server.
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
pub fn host(config: Config, host: String) -> Config {
  Config(..config, host:)
}

/// Sets the port of the server.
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
pub fn port(config: Config, port: Int) -> Config {
  Config(..config, port:)
}

/// Sets the database.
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
pub fn database(config: Config, database: String) -> Config {
  Config(..config, database:)
}

/// Sets the database user.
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
pub fn user(config: Config, user: String) -> Config {
  Config(..config, user:)
}

/// Sets the password of the user.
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
pub fn password(config: Config, password: String) -> Config {
  Config(..config, password: login_config.password(password))
}

/// Sets the number of connections of the pool.
///
/// ### A pool for many short queries <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/busy_service.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/config.{
///   type Config, TimeoutAfter, set_checkout_timeout, set_pool_size,
///   set_query_timeout,
/// }
///
/// /// A pool for a service with many short queries: 20 connections, at most
/// /// 2 seconds for each query, and at most 500 ms of wait for a free
/// /// connection.
/// pub fn busy_service(config: Config) -> Config {
///   config
///   |> set_pool_size(20)
///   |> set_query_timeout(TimeoutAfter(milliseconds: 2000))
///   |> set_checkout_timeout(500)
/// }
/// ```
pub fn set_pool_size(config: Config, pool_size: Int) -> Config {
  Config(..config, pool_size:)
}

/// Sets the longest time that one query, or one command of a
/// transaction, may take: `TimeoutAfter(milliseconds:)`, or `NoTimeout`
/// for a query that may run until the server answers, such as a
/// migration that builds an index. The default is
/// `TimeoutAfter(milliseconds: 5000)`. A `TimeoutAfter` below 1 is
/// `InvalidConfig` at `start_pool` and at `create_pool_child`.
///
/// ### Let migrations run with no query timeout <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/migration_config.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/config.{type Config, NoTimeout, set_query_timeout}
///
/// /// The config of the pool that runs the migrations: a migration such as
/// /// `CREATE INDEX CONCURRENTLY` can take far longer than a query of the
/// /// app.
/// pub fn migration_config(config: Config) -> Config {
///   config
///   |> set_query_timeout(NoTimeout)
/// }
/// ```
pub fn set_query_timeout(config: Config, timeout: QueryTimeout) -> Config {
  Config(..config, query_timeout: timeout)
}

/// Sets the longest time in milliseconds that a call waits for a free
/// connection. The default is 5000. A value below 1 is `InvalidConfig` at
/// `start_pool` and at `create_pool_child`.
///
/// ### A pool for many short queries <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/busy_service.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/config.{
///   type Config, TimeoutAfter, set_checkout_timeout, set_pool_size,
///   set_query_timeout,
/// }
///
/// /// A pool for a service with many short queries: 20 connections, at most
/// /// 2 seconds for each query, and at most 500 ms of wait for a free
/// /// connection.
/// pub fn busy_service(config: Config) -> Config {
///   config
///   |> set_pool_size(20)
///   |> set_query_timeout(TimeoutAfter(milliseconds: 2000))
///   |> set_checkout_timeout(500)
/// }
/// ```
pub fn set_checkout_timeout(config: Config, milliseconds: Int) -> Config {
  Config(..config, checkout_timeout_milliseconds: milliseconds)
}

/// Sets the longest time in milliseconds of each TCP connect, TLS answer
/// and TLS handshake of a new connection. The default is 5000. A value
/// below 1 is `InvalidConfig` at `start_pool` and at `create_pool_child`.
///
/// ### A pool on a distant server <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/distant_server.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/config.{
///   type Config, host, set_cancel_timeout, set_connect_timeout,
///   set_health_check_interval, set_return_rollback_timeout, set_setup_timeout,
/// }
///
/// /// A pool on a server in another region: more time to connect and to log
/// /// in, less time for a cancel, and fewer health checks. Each time is in
/// /// milliseconds.
/// pub fn distant_server(config: Config) -> Config {
///   config
///   |> host("db.eu-west.example.com")
///   |> set_connect_timeout(3000)
///   |> set_setup_timeout(15_000)
///   |> set_cancel_timeout(1000)
///   |> set_health_check_interval(60_000)
///   |> set_return_rollback_timeout(5000)
/// }
/// ```
pub fn set_connect_timeout(config: Config, milliseconds: Int) -> Config {
  Config(..config, connect_timeout_milliseconds: milliseconds)
}

/// Sets the longest time in milliseconds of one setup of a new
/// connection: the TCP connect, TLS and the login together. The default
/// is 10_000. A value below 1 is `InvalidConfig` at `start_pool` and at
/// `create_pool_child`.
///
/// ### A pool on a distant server <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/distant_server.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/config.{
///   type Config, host, set_cancel_timeout, set_connect_timeout,
///   set_health_check_interval, set_return_rollback_timeout, set_setup_timeout,
/// }
///
/// /// A pool on a server in another region: more time to connect and to log
/// /// in, less time for a cancel, and fewer health checks. Each time is in
/// /// milliseconds.
/// pub fn distant_server(config: Config) -> Config {
///   config
///   |> host("db.eu-west.example.com")
///   |> set_connect_timeout(3000)
///   |> set_setup_timeout(15_000)
///   |> set_cancel_timeout(1000)
///   |> set_health_check_interval(60_000)
///   |> set_return_rollback_timeout(5000)
/// }
/// ```
pub fn set_setup_timeout(config: Config, milliseconds: Int) -> Config {
  Config(..config, setup_timeout_milliseconds: milliseconds)
}

/// Sets the longest time in milliseconds of the cancel after a query
/// timeout. When the cancel takes longer, the pool closes and replaces
/// the connection. The default is 2000. A value below 1 is
/// `InvalidConfig` at `start_pool` and at `create_pool_child`.
///
/// ### A pool on a distant server <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/distant_server.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/config.{
///   type Config, host, set_cancel_timeout, set_connect_timeout,
///   set_health_check_interval, set_return_rollback_timeout, set_setup_timeout,
/// }
///
/// /// A pool on a server in another region: more time to connect and to log
/// /// in, less time for a cancel, and fewer health checks. Each time is in
/// /// milliseconds.
/// pub fn distant_server(config: Config) -> Config {
///   config
///   |> host("db.eu-west.example.com")
///   |> set_connect_timeout(3000)
///   |> set_setup_timeout(15_000)
///   |> set_cancel_timeout(1000)
///   |> set_health_check_interval(60_000)
///   |> set_return_rollback_timeout(5000)
/// }
/// ```
pub fn set_cancel_timeout(config: Config, milliseconds: Int) -> Config {
  Config(..config, cancel_timeout_milliseconds: milliseconds)
}

/// Sets the time in milliseconds between two health checks of a
/// connection that was free and unused for the whole interval. The
/// default is 30_000. A value below 1 is `InvalidConfig` at `start_pool` and
/// at `create_pool_child`.
///
/// ### A pool on a distant server <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/distant_server.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/config.{
///   type Config, host, set_cancel_timeout, set_connect_timeout,
///   set_health_check_interval, set_return_rollback_timeout, set_setup_timeout,
/// }
///
/// /// A pool on a server in another region: more time to connect and to log
/// /// in, less time for a cancel, and fewer health checks. Each time is in
/// /// milliseconds.
/// pub fn distant_server(config: Config) -> Config {
///   config
///   |> host("db.eu-west.example.com")
///   |> set_connect_timeout(3000)
///   |> set_setup_timeout(15_000)
///   |> set_cancel_timeout(1000)
///   |> set_health_check_interval(60_000)
///   |> set_return_rollback_timeout(5000)
/// }
/// ```
pub fn set_health_check_interval(config: Config, milliseconds: Int) -> Config {
  Config(..config, health_check_interval_milliseconds: milliseconds)
}

/// Sets the longest time in milliseconds of the `ROLLBACK` that the pool
/// sends when a call gives back a connection with a transaction open.
/// When the rollback takes longer, the pool replaces the connection. The
/// default is 5000. A value below 1 is `InvalidConfig` at `start_pool` and at
/// `create_pool_child`.
///
/// ### A pool on a distant server <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/distant_server.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/config.{
///   type Config, host, set_cancel_timeout, set_connect_timeout,
///   set_health_check_interval, set_return_rollback_timeout, set_setup_timeout,
/// }
///
/// /// A pool on a server in another region: more time to connect and to log
/// /// in, less time for a cancel, and fewer health checks. Each time is in
/// /// milliseconds.
/// pub fn distant_server(config: Config) -> Config {
///   config
///   |> host("db.eu-west.example.com")
///   |> set_connect_timeout(3000)
///   |> set_setup_timeout(15_000)
///   |> set_cancel_timeout(1000)
///   |> set_health_check_interval(60_000)
///   |> set_return_rollback_timeout(5000)
/// }
/// ```
pub fn set_return_rollback_timeout(
  config: Config,
  milliseconds: Int,
) -> Config {
  Config(..config, return_rollback_timeout_milliseconds: milliseconds)
}

/// Sets the delays of the reconnect backoff: the delay of the first
/// attempt, doubled for each attempt after it up to the longest delay.
/// The default is 100 and 10_000. A first delay below 1, or a longest delay
/// below the first, is `InvalidConfig` at `start_pool` and at
/// `create_pool_child`, with the fault `InvalidReconnectDelays`.
///
/// ### Slower reconnects with no jitter <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/reconnect_settings.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/config.{
///   type Config, set_reconnect_delays, set_reconnect_strategy,
/// }
/// import dream_postgres/reconnect.{type ReconnectStep}
///
/// /// Waits 500 ms before the first reconnect, doubles the wait after each
/// /// failed attempt, and never waits longer than 30 seconds.
/// pub fn slow_reconnects(config: Config) -> Config {
///   config
///   |> set_reconnect_delays(
///     first_delay_milliseconds: 500,
///     longest_delay_milliseconds: 30_000,
///   )
///   |> set_reconnect_strategy(without_jitter)
/// }
///
/// /// Waits the whole capped delay of each step, with no random part.
/// pub fn without_jitter(step: ReconnectStep) -> Int {
///   step.capped_delay_milliseconds
/// }
/// ```
pub fn set_reconnect_delays(
  config: Config,
  first_delay_milliseconds first: Int,
  longest_delay_milliseconds longest: Int,
) -> Config {
  Config(
    ..config,
    reconnect_first_delay_milliseconds: first,
    reconnect_longest_delay_milliseconds: longest,
  )
}

/// Sets how long a connection waits before each attempt to connect again.
/// The function gets the step and gives the wait in milliseconds; the
/// wait is kept between 0 and the longest delay. The default is
/// `get_jitter_delay`.
///
/// ### Slower reconnects with no jitter <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/reconnect_settings.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/config.{
///   type Config, set_reconnect_delays, set_reconnect_strategy,
/// }
/// import dream_postgres/reconnect.{type ReconnectStep}
///
/// /// Waits 500 ms before the first reconnect, doubles the wait after each
/// /// failed attempt, and never waits longer than 30 seconds.
/// pub fn slow_reconnects(config: Config) -> Config {
///   config
///   |> set_reconnect_delays(
///     first_delay_milliseconds: 500,
///     longest_delay_milliseconds: 30_000,
///   )
///   |> set_reconnect_strategy(without_jitter)
/// }
///
/// /// Waits the whole capped delay of each step, with no random part.
/// pub fn without_jitter(step: ReconnectStep) -> Int {
///   step.capped_delay_milliseconds
/// }
/// ```
pub fn set_reconnect_strategy(
  config: Config,
  strategy: fn(ReconnectStep) -> Int,
) -> Config {
  Config(..config, reconnect_strategy: strategy)
}

/// Adds an interceptor after the ones added before. Each query and `run_sql` call
/// of the pool, also in a transaction, goes through the interceptors in
/// the order they were added. See `dream_postgres/interceptor`.
///
/// ### Add two interceptors to the config <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/start_tagged_pool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/config.{type Config, intercept}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection, start_pool}
/// import snippets/request_tagging.{log_slow_queries, tag_with_app_name}
///
/// pub fn start_tagged_pool(
///   config: Config,
/// ) -> Result(Connection, Error(PostgresError)) {
///   config
///   |> intercept(tag_with_app_name)
///   |> intercept(log_slow_queries)
///   |> start_pool
/// }
/// ```
pub fn intercept(config: Config, added_interceptor: Interceptor) -> Config {
  Config(
    ..config,
    interceptors: append(config.interceptors, [added_interceptor]),
  )
}

/// Replaces each `secret` with `replacement` in each copy of a request that
/// leaves the process: the SQL of a recording, the SQL of a `PostgresError`,
/// and the text of the trace span of each statement. The database and the
/// app always get the real values. The texts are replaced in the order they
/// were added.
///
/// ### Declare the secrets of the app <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/app_config.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/codec.{text}
/// import dream_postgres/config.{
///   type Config, add_secret_column, add_secret_text, intercept,
/// }
/// import snippets/request_tagging.{tag_with_app_name}
///
/// /// The config of the app, shared by the app and its tests. `config` points
/// /// at the server of each run.
/// pub fn app_config(config: Config) -> Config {
///   config
///   |> intercept(tag_with_app_name)
///   |> add_secret_text("sk_live_", with: "sk_test_")
///   |> add_secret_column("token", text, with: "token-redacted")
/// }
/// ```
pub fn add_secret_text(
  config: Config,
  secret: String,
  with replacement: String,
) -> Config {
  Config(..config, secrets: text(config.secrets, secret, with: replacement))
}

/// Replaces the value of each column called `name` in the rows that a
/// recorder saves with `replacement`, written with `codec`. A NULL stays
/// NULL. The rows of a `run_sql` call are not read, so they do not change.
///
/// ### Declare the secrets of the app <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/app_config.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/codec.{text}
/// import dream_postgres/config.{
///   type Config, add_secret_column, add_secret_text, intercept,
/// }
/// import snippets/request_tagging.{tag_with_app_name}
///
/// /// The config of the app, shared by the app and its tests. `config` points
/// /// at the server of each run.
/// pub fn app_config(config: Config) -> Config {
///   config
///   |> intercept(tag_with_app_name)
///   |> add_secret_text("sk_live_", with: "sk_test_")
///   |> add_secret_column("token", text, with: "token-redacted")
/// }
/// ```
pub fn add_secret_column(
  config: Config,
  name: String,
  codec: Codec(a),
  with replacement: a,
) -> Config {
  Config(
    ..config,
    secrets: column(config.secrets, name, codec, with: replacement),
  )
}

/// Attaches a started recorder: `start_pool` and `create_pool_child` then make the
/// connection of the recorder's mode. In `Record` mode it is a pool with
/// the recorder after all other interceptors. In `Playback` mode it has no
/// database: `start_pool` gives a connection that the recording answers, and
/// `create_pool_child` gives a pool under the name that starts no connection and
/// answers from the recording. In `Passthrough` mode it is a pool, and
/// nothing is saved. `stop_pool` of the connection stops the recorder.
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
pub fn record(config: Config, test_recorder: Recorder) -> Config {
  Config(..config, recorder: Some(test_recorder))
}

/// Sets how each connection uses TLS. The default is `TlsRequired` with
/// `CheckAuthorityAndHost(SystemAuthorities)`, so a server with no TLS or
/// with a certificate that the system does not trust gives no
/// connection.
///
/// ### Trust a private certificate authority <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/start_pool_with_private_authority.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/config.{
///   AuthorityFile, CheckAuthorityAndHost, TlsRequired, default_config, host, tls,
/// }
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection, start_pool}
///
/// pub fn start_pool_with_private_authority(
///   server_host: String,
/// ) -> Result(Connection, Error(PostgresError)) {
///   default_config()
///   |> host(server_host)
///   |> tls(TlsRequired(
///     check: CheckAuthorityAndHost(AuthorityFile("/etc/ssl/database-ca.crt")),
///     direct: False,
///   ))
///   |> start_pool
/// }
/// ```
pub fn tls(config: Config, tls: Tls) -> Config {
  Config(..config, tls:)
}

/// Sets how each connection keeps its prepared statements. The default is
/// `CacheStatements(512)`. A `CacheStatements` limit below 1 is
/// `InvalidConfig` at `start_pool` and at `create_pool_child`, with the fault
/// `InvalidStatementCacheLimit`. `NoStatementCache` is the way to turn the
/// cache off.
///
/// ### Prepare each statement again for each run <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/start_pool_without_statement_cache.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/config.{type Config, NoStatementCache, set_statement_cache}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection, start_pool}
///
/// pub fn start_pool_without_statement_cache(
///   config: Config,
/// ) -> Result(Connection, Error(PostgresError)) {
///   config
///   |> set_statement_cache(NoStatementCache)
///   |> start_pool
/// }
/// ```
pub fn set_statement_cache(
  config: Config,
  statement_cache: StatementCache,
) -> Config {
  Config(..config, statement_cache:)
}

/// Sends each notice of each connection of the pool to the subject, as it
/// arrives: the notices of the statements, and the notices that come
/// between them. A notice that came before the pool stopped reaches the
/// subject before `stop_pool` returns. If a named recipient is missing
/// at delivery, the pool drops that notice subscription on every member.
/// Queries continue. Start a new pool to subscribe again.
///
/// ### Send the notices to a subject <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/start_pool_with_notices.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/config.{type Config, type ServerNotice, notices}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection, start_pool}
/// import gleam/erlang/process.{type Subject}
///
/// pub fn start_pool_with_notices(
///   config: Config,
///   notice_subject: Subject(ServerNotice(String)),
/// ) -> Result(Connection, Error(PostgresError)) {
///   config
///   |> notices(notice_subject)
///   |> start_pool
/// }
/// ```
pub fn notices(
  config: Config,
  subject: Subject(ServerNotice(String)),
) -> Config {
  Config(..config, notices: Some(subject))
}

/// Sends each event of the pool to the subject, in the order the pool
/// changed. An event that came before the pool stopped reaches the
/// subject before `stop_pool` returns. If delivery to a named recipient
/// fails, the pool drops that subscription and continues serving queries.
///
/// ### Send the pool events to a subject <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/start_pool_with_events.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/config.{type Config, type PoolEvent, set_pool_events}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection, start_pool}
/// import gleam/erlang/process.{type Subject}
///
/// pub fn start_pool_with_events(
///   config: Config,
///   event_subject: Subject(PoolEvent),
/// ) -> Result(Connection, Error(PostgresError)) {
///   config
///   |> set_pool_events(event_subject)
///   |> start_pool
/// }
/// ```
pub fn set_pool_events(config: Config, subject: Subject(PoolEvent)) -> Config {
  Config(..config, pool_events: Some(subject))
}

/// Gets the settings of a config that are safe to log.
///
/// Returns the host, the port, the database and the user. The settings never
/// hold the password.
///
/// ### Log the target of a config <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/target_line.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/config.{type Config, get_connection_settings}
/// import gleam/int.{to_string}
///
/// /// The host and the port of a config, for a log line. The settings never
/// /// hold the password.
/// pub fn format_target(config: Config) -> String {
///   let settings = get_connection_settings(config)
///   settings.host <> ":" <> to_string(settings.port)
/// }
/// ```
pub fn get_connection_settings(config: Config) -> ConnectionSettings {
  ConnectionSettings(
    host: config.host,
    port: config.port,
    database: config.database,
    user: config.user,
    pool_size: config.pool_size,
    query_timeout: config.query_timeout,
    tls: config.tls,
    statement_cache: config.statement_cache,
    connect_timeout_milliseconds: config.connect_timeout_milliseconds,
    setup_timeout_milliseconds: config.setup_timeout_milliseconds,
    checkout_timeout_milliseconds: config.checkout_timeout_milliseconds,
    cancel_timeout_milliseconds: config.cancel_timeout_milliseconds,
    health_check_interval_milliseconds: config.health_check_interval_milliseconds,
    return_rollback_timeout_milliseconds: config.return_rollback_timeout_milliseconds,
    reconnect_first_delay_milliseconds: config.reconnect_first_delay_milliseconds,
    reconnect_longest_delay_milliseconds: config.reconnect_longest_delay_milliseconds,
  )
}

/// The most connections the pool of the config holds.
@internal
pub fn get_connection_count(config: Config) -> Int {
  config.pool_size
}

/// Refuses a time setting below 1 millisecond, before anything starts. A
/// query timeout of `NoTimeout` has no time to check.
@internal
pub fn validate_times(config: Config) -> Result(Nil, Error(PostgresError)) {
  use <- handle_query_timeout_below_one_refusal(config.query_timeout)
  use <- handle_below_one_refusal(
    config.checkout_timeout_milliseconds,
    InvalidCheckoutTimeout,
  )
  use Nil <- try(validate_transport_times(config))
  use Nil <- try(
    validate_health_check_interval(config.health_check_interval_milliseconds)
    |> map_error(create_pool_start_failure),
  )
  use <- handle_below_one_refusal(
    config.return_rollback_timeout_milliseconds,
    InvalidReturnRollbackTimeout,
  )
  validate_session_policy(config)
}

/// Standalone connections and listeners use the session deadlines but
/// never wait for a pool checkout, health check or return rollback.
@internal
pub fn validate_session_times(
  config: Config,
) -> Result(Nil, Error(PostgresError)) {
  use <- handle_query_timeout_below_one_refusal(config.query_timeout)
  use Nil <- try(validate_transport_times(config))
  validate_session_policy(config)
}

fn validate_transport_times(
  config: Config,
) -> Result(Nil, Error(PostgresError)) {
  use <- handle_below_one_refusal(
    config.connect_timeout_milliseconds,
    InvalidConnectTimeout,
  )
  use <- handle_below_one_refusal(
    config.setup_timeout_milliseconds,
    InvalidSetupTimeout,
  )
  use <- handle_below_one_refusal(
    config.cancel_timeout_milliseconds,
    InvalidCancelTimeout,
  )
  Ok(Nil)
}

fn validate_session_policy(
  config: Config,
) -> Result(Nil, Error(PostgresError)) {
  use <- handle_reconnect_delays_refusal(
    config.reconnect_first_delay_milliseconds,
    config.reconnect_longest_delay_milliseconds,
  )
  handle_statement_cache_limit_refusal(config.statement_cache)
}

fn handle_statement_cache_limit_refusal(
  statement_cache: StatementCache,
) -> Result(Nil, Error(PostgresError)) {
  case statement_cache {
    CacheStatements(limit:) if limit < 1 ->
      Error(
        create_queryless_failure(
          InvalidConfig(InvalidStatementCacheLimit(limit:)),
        ),
      )
    CacheStatements(..) | NoStatementCache -> Ok(Nil)
  }
}

fn handle_reconnect_delays_refusal(
  first: Int,
  longest: Int,
  next: fn() -> Result(Nil, Error(PostgresError)),
) -> Result(Nil, Error(PostgresError)) {
  case has_invalid_delays(first, longest) {
    True ->
      Error(
        create_queryless_failure(
          InvalidConfig(InvalidReconnectDelays(first:, longest:)),
        ),
      )
    False -> next()
  }
}

fn handle_query_timeout_below_one_refusal(
  timeout: QueryTimeout,
  next: fn() -> Result(Nil, Error(PostgresError)),
) -> Result(Nil, Error(PostgresError)) {
  case timeout {
    TimeoutAfter(milliseconds:) ->
      handle_below_one_refusal(milliseconds, InvalidQueryTimeout, next)
    NoTimeout -> next()
  }
}

fn handle_below_one_refusal(
  milliseconds: Int,
  fault: fn(Int) -> ConfigFault,
  next: fn() -> Result(Nil, Error(PostgresError)),
) -> Result(Nil, Error(PostgresError)) {
  case milliseconds < 1 {
    True -> Error(create_queryless_failure(InvalidConfig(fault(milliseconds))))
    False -> next()
  }
}

/// How the recorder of the config, if any, takes part in the connection.
@internal
pub fn recorder_attachment(config: Config) -> Attachment {
  config.recorder
  |> map(recorder.attachment(_, config.secrets))
  |> unwrap(PlainPool)
}

/// The settings that each call on the pool of the config needs.
@internal
pub fn pool_settings(
  config: Config,
  lowest_interceptors: List(Interceptor),
  replay: Option(Replay),
) -> Settings {
  new_settings(
    host: config.host,
    port: config.port,
    query_deadline: create_request_deadline(config.query_timeout),
    checkout_timeout_milliseconds: config.checkout_timeout_milliseconds,
    interceptors: config.interceptors,
    lowest_interceptors:,
    secrets: config.secrets,
    recorder: config.recorder,
    replay:,
  )
}

/// The deadline that the driver gives each request of a query.
/// The deadline of the driver for a query timeout.
@internal
pub fn create_request_deadline(timeout: QueryTimeout) -> RequestDeadline {
  case timeout {
    TimeoutAfter(milliseconds:) -> Within(milliseconds:)
    NoTimeout -> Unbounded
  }
}

/// The config of the driver pool for the config, with its settings as the
/// data of each connection.
@internal
pub fn create_pool_config(
  config: Config,
  lowest_interceptors: List(Interceptor),
  replay: Option(Replay),
) -> Result(PoolConfig(Settings), Error(PostgresError)) {
  let settings = get_connection_settings(config)
  let attachment = pool_settings(config, lowest_interceptors, replay)
  use address <- try(get_address(config))
  use login_config <- try(create_login_config(config, utf8_text(), []))
  Ok(pool_settings.PoolConfig(
    connection: create_connection_config(
      config,
      address,
      login_config,
      config.notices,
    ),
    health_check_interval_milliseconds: settings.health_check_interval_milliseconds,
    health_check_deadline_milliseconds: 5000,
    rollback_deadline_milliseconds: settings.return_rollback_timeout_milliseconds,
    shutdown_deadline_milliseconds: 5000,
    events: map(
      config.pool_events,
      to(_, pool_event(_, config.host, config.port)),
    ),
    attachment:,
  ))
}

fn get_address(config: Config) -> Result(Address, Error(PostgresError)) {
  transport.address(config.host, config.port)
  |> map_error(create_address_failure)
}

fn create_login_config(
  config: Config,
  text: SessionText(text),
  parameters: List(#(String, String)),
) -> Result(login_config.LoginConfig(text), Error(PostgresError)) {
  login_config.new(
    user: config.user,
    database: config.database,
    password: config.password,
    parameters:,
    channel_binding: login_config.PreferChannelBinding,
    protocol_version: message.Protocol30,
    text:,
  )
  |> map_error(create_login_failure)
}

fn create_connection_config(
  config: Config,
  address: Address,
  login_config: login_config.LoginConfig(text),
  notices: Option(Subject(ServerNotice(text))),
) -> ConnectionConfig(text) {
  let settings = get_connection_settings(config)
  ConnectionConfig(
    transport: TransportConfig(
      address:,
      tls: transport_tls(config.tls),
      connect_timeout_milliseconds: settings.connect_timeout_milliseconds,
      send_timeout_milliseconds: 5000,
    ),
    login: login_config,
    setup_timeout_milliseconds: settings.setup_timeout_milliseconds,
    cancel_timeout_milliseconds: settings.cancel_timeout_milliseconds,
    reconnect: Backoff(
      first_delay_milliseconds: config.reconnect_first_delay_milliseconds,
      longest_delay_milliseconds: config.reconnect_longest_delay_milliseconds,
      strategy: config.reconnect_strategy,
    ),
    events: None,
    notifications: None,
    notices: map(notices, to(_, server_notice)),
    statements: statement_caching(config.statement_cache),
  )
}

/// The config of a connection that reads the server's own encoding as
/// bytes, for `server_text`: `client_encoding` is `SQL_ASCII`, `options`
/// are its startup options, and each notice goes to `notices`.
@internal
pub fn create_server_text_connection_config(
  config: Config,
  options: String,
  notices: Subject(ServerNotice(BitArray)),
) -> Result(ConnectionConfig(BitArray), Error(PostgresError)) {
  use Nil <- try(validate_session_times(config))
  use address <- try(get_address(config))
  use login_config <- try(
    create_login_config(config, server_encoded_text(), [#("options", options)]),
  )
  Ok(create_connection_config(config, address, login_config, Some(notices)))
}

/// The TLS setting of the driver for the TLS of the config.
fn transport_tls(tls: Tls) -> transport.Tls {
  case tls {
    TlsOff -> NoTls
    TlsPreferred -> PreferTls
    TlsRequired(check:, direct:) ->
      RequireTls(certificate_check(check), negotiation(direct))
  }
}

fn certificate_check(check: CertificateCheck) -> transport.CertificateCheck {
  case check {
    NoCertificateCheck -> transport.NoCertificateCheck
    CheckAuthority(authorities:) ->
      transport.CheckAuthority(transport_authorities(authorities))
    CheckAuthorityAndHost(authorities:) ->
      transport.CheckAuthorityAndHost(transport_authorities(authorities))
  }
}

fn transport_authorities(authorities: Authorities) -> transport.Authorities {
  case authorities {
    SystemAuthorities -> transport.SystemAuthorities
    AuthorityFile(path:) -> transport.AuthorityFile(path:)
    AuthorityCertificates(certificates:) ->
      transport.AuthorityCertificates(certificates:)
  }
}

fn negotiation(direct: Bool) -> TlsNegotiation {
  case direct {
    True -> DirectNegotiation
    False -> PostgresNegotiation
  }
}

/// The statement setting of the driver for the statement cache of the
/// config.
fn statement_caching(statement_cache: StatementCache) -> StatementCaching {
  case statement_cache {
    CacheStatements(limit:) -> connection_settings.CacheStatements(limit:)
    NoStatementCache -> UnnamedStatements
  }
}

/// The notice of the client for a notice report of the driver, with the
/// texts of the session.
fn server_notice(report: ServerReport(text)) -> ServerNotice(text) {
  let ServerReport(
    severity:,
    localized_severity:,
    code:,
    message:,
    detail:,
    hint:,
    position:,
    internal_position:,
    internal_query:,
    context:,
    schema:,
    table:,
    column:,
    data_type:,
    constraint:,
    file:,
    line:,
    routine:,
    other_fields:,
  ) = report
  ServerNotice(
    severity: parse_severity(severity),
    sql_state: parse_sql_state(code),
    message:,
    detail:,
    hint:,
    position:,
    internal_position:,
    internal_query:,
    context:,
    schema:,
    table:,
    column:,
    data_type:,
    constraint:,
    file:,
    line:,
    routine:,
    localized_severity:,
    other_fields:,
  )
}

/// The pool event of the client for a pool event of the driver. `host`
/// and `port` are the server of the pool, for a connect error.
fn pool_event(
  event: pool_event.PoolEvent,
  host: String,
  port: Int,
) -> PoolEvent {
  case event {
    pool_event.MemberConnected(slot:) -> Connected(slot:)
    pool_event.MemberDisconnected(slot:, error: end) ->
      Disconnected(
        slot:,
        reason: failure(None, None, create_connection_end_reason(end, identity)),
      )
    pool_event.MemberReconnected(slot:) -> Reconnected(slot:)
    pool_event.MemberConnectFailed(slot:, error: connect_error) ->
      ConnectFailed(
        slot:,
        error: failure(
          None,
          None,
          error.ConnectFailed(create_connect_failure(connect_error, host, port)),
        ),
      )
    pool_event.MemberReplacing(slot:) -> Replacing(slot:)
    pool_event.MemberFree(slot:) -> Free(slot:)
    pool_event.HoldWaiting(waiting:) -> Waiting(count: waiting)
    pool_event.MemberHeld(slot:) -> Held(slot:)
    pool_event.MemberReturned(slot:) -> Returned(slot:)
    pool_event.HoldRefused(error: hold_error) ->
      Refused(error: failure(
        None,
        None,
        create_checkout_error_reason(hold_error, host, port),
      ))
    pool_event.PoolStopping -> Stopping
  }
}

fn get_login_password(password: Option(String)) -> login_config.Password {
  case password {
    Some(text) -> login_config.password(text)
    None -> login_config.no_password()
  }
}

/// The default config, with the parts of a database URL. A part that the
/// URL does not give keeps the default, except the database: with no
/// database, the database is the user, as in libpq.
@internal
pub fn apply_url_parts(
  host host: Option(String),
  port port: Option(Int),
  user user: Option(String),
  password password: Option(String),
  database database: Option(String),
  tls tls: Tls,
) -> Config {
  let default = default_config()
  let url_user = unwrap(user, default.user)
  Config(
    ..default,
    host: unwrap(host, default.host),
    port: unwrap(port, default.port),
    user: url_user,
    password: get_login_password(password),
    database: unwrap(database, url_user),
    tls:,
  )
}

fn create_address_failure(address_error) {
  create_queryless_failure(error.InvalidConfig(address_fault(address_error)))
}

fn create_login_failure(config_error) {
  create_queryless_failure(
    error.InvalidConfig(login_config_fault(config_error)),
  )
}

fn has_invalid_delays(first: Int, longest: Int) -> Bool {
  first < 1 || longest < first
}
