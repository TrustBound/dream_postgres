//// The challenge offered by a disposable local server and the transport
//// that PostgreSQL reports for an authenticated public client.

import dream_errors.{get_cause}
import dream_postgres/codec.{bool, text}
import dream_postgres/config.{
  type Config, AuthorityCertificates, CheckAuthorityAndHost, TlsRequired,
  get_connection_settings, password, set_pool_size, tls, user,
}
import dream_postgres/error.{ConnectFailed, LoginRefused, get_sql_state}
import dream_postgres/pool.{start_pool, stop_pool}
import dream_postgres/query.{one, query, run_sql}
import dream_postgres/row.{column, row}
import dream_postgres/sql_state.{NoActiveSqlTransaction, sql_state_to_string}
import dream_postgres/url.{parse_database_url}
import driver/raw_socket.{first_message}
import driver/servers.{database, server_without_tls}
import driver/test_files.{read_pem_certificate}
import fixtures/driver_tls.{certificate_authority}
import fixtures/login_message_bytes.{startup_message_bytes}
import fixtures/protocol_peer.{observe_connection}
import fixtures/server_pools.{config}
import gleam/int.{to_string}
import gleam/option.{Some}
import gleam/result.{map_error, try}
import gleam/string.{inspect}

/// Handle for a pair of client-first messages on the local test peer.
type Challenge

/// A separate connection checks the first frame of the configured server.
pub type Negotiation {
  /// No encryption after the server selected plain TCP.
  Plain
  /// Upgrade to TLS after the server accepts an SSLRequest.
  Negotiated
  /// Start with TLS on PostgreSQL 17 or later.
  Direct
}

/// Startup reply and the authenticated session on the same loopback server.
pub type LoginProbe {
  /// PostgreSQL includes the user and TLS state for this session.
  LoginProbe(
    message: BitArray,
    user_name: String,
    encrypted: Bool,
    certificate: BitArray,
  )
}

/// Connect with a trusted local CA supplied as DER.
pub fn der_settings(port) {
  use der <- try(read_pem_certificate(certificate_authority))
  Ok(
    config(port)
    |> tls(TlsRequired(
      CheckAuthorityAndHost(AuthorityCertificates([der])),
      False,
    )),
  )
}

/// Verify the first authentication message of the fixture and run a query
/// through the client, using no password for the trusted login.
pub fn check_login(settings: Result(Config, String), method) {
  use connection_config <- try(settings)
  let port = get_connection_settings(connection_config).port
  let startup =
    startup_message_bytes(0, "dream_trust", [#("database", database)])
  let actual = login_settings(port, connection_config)
  use pool <- try(
    actual |> set_pool_size(1) |> start_pool |> map_error(inspect),
  )
  let result =
    one(
      query(
        "SELECT current_user::text, ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid()",
      ),
      read_session(),
      pool,
    )
  stop_pool(pool)
  use #(account, encrypted) <- try(map_error(result, inspect))
  use #(message, certificate) <- try(first_reply(
    port,
    startup,
    method,
    certificate_authority,
  ))
  Ok(LoginProbe(message, account, encrypted, certificate))
}

/// Authenticate with the caller's public settings and check the backend
/// is idle, belongs to the expected account and uses the intended transport.
pub fn authenticate(port, account, secret, encrypted) {
  use settings <- try(session_settings(port, encrypted))
  use pool <- try(
    settings
    |> user(account)
    |> password(secret)
    |> set_pool_size(1)
    |> start_pool
    |> map_error(inspect),
  )
  let result = read_login(pool)
  stop_pool(pool)
  result
}

/// Exercise percent decoding and login on the public URL path.
pub fn read_url_login(port) {
  use settings <- try(url_settings(port, "dr%65am"))
  use pool <- try(
    settings |> set_pool_size(1) |> start_pool |> map_error(inspect),
  )
  let result = read_login(pool)
  stop_pool(pool)
  result
}

/// A decoded zero byte must be rejected before the server is contacted.
pub fn read_invalid_password(port) {
  use settings <- try(url_settings(port, "dr%00eam"))
  observe_connection(settings, "")
}

/// Expose only SQLSTATE for a failed public login.
pub fn read_login_code(port, account, secret) {
  let settings = config(port) |> user(account) |> password(secret)
  use failure <- try(observe_connection(settings, ""))
  case failure {
    ConnectFailed(LoginRefused(report)) ->
      Ok(sql_state_to_string(report.sql_state))
    other -> Error("Unexpected login failure: " <> inspect(other))
  }
}

/// Compare fresh nonces on two client-first messages. The peer ends the
/// exchange before a password proof and reports only the mechanism and length.
pub fn check_mechanism(server_port, encrypted, plus) {
  use methods <- try(read_methods(server_port, plus))
  use #(port, challenge) <- try(start_challenge(encrypted, methods))
  use settings <- try(session_settings(port, encrypted))
  use _closed <- try(observe_connection(settings, ""))
  use _closed <- try(observe_connection(settings, ""))
  check_exchange(challenge)
}

/// Ask the server directly for protocol 3.2. The public client speaks 3.0.
pub fn read_minor_version(port) {
  let startup =
    startup_message_bytes(2, "dream_trust", [#("database", database)])
  use answer <- try(first_message(port, startup))
  check_minor_version(answer)
}

fn check_minor_version(answer) {
  case answer {
    <<"v", 12:32, 3:16, minor:16, 0:32>> -> Ok(minor)
    <<"R", 8:32, 0:32>> -> Ok(2)
    _ -> Error("Expected a negotiation or AuthenticationOk")
  }
}

// Replay the offer from the actual server under test. The TLS fallback
// case deliberately uses the plain server offer over a verified TLS socket.
fn read_methods(port, plus) {
  let startup = startup_message_bytes(0, "dream", [#("database", database)])
  let method = negotiation(plus)
  use #(reply, _certificate) <- try(first_reply(
    port,
    startup,
    method,
    certificate_authority,
  ))
  case reply {
    <<10:32, methods:bytes>> -> Ok(methods)
    _ -> Error("The selected server did not offer SASL")
  }
}

fn negotiation(plus) {
  case plus {
    True -> Negotiated
    False -> Plain
  }
}

fn session_settings(port, encrypted) {
  case encrypted {
    True -> der_settings(port)
    False -> Ok(config(port))
  }
}

fn url_settings(port, secret) {
  let url =
    "postgres://dream:"
    <> secret
    <> "@localhost:"
    <> to_string(port)
    <> "/"
    <> database
    <> "?sslmode=disable"
  parse_database_url(url) |> map_error(inspect)
}

fn read_login(pool) {
  use session <- try(
    one(
      query(
        "SELECT current_user::text, ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid()",
      ),
      read_session(),
      pool,
    )
    |> map_error(inspect),
  )
  case run_sql("SAVEPOINT before_begin", pool) {
    Error(problem) -> verify_idle(problem, session)
    Ok(Nil) -> Error("Login left a transaction open")
  }
}

fn verify_idle(problem, session) {
  case get_sql_state(problem) {
    Some(NoActiveSqlTransaction) -> Ok(session)
    _ -> Error(inspect(get_cause(problem)))
  }
}

fn login_settings(port, settings) {
  case port == server_without_tls {
    True -> settings
    False -> settings |> user("dream_trust") |> password("")
  }
}

fn read_session() {
  use account <- column(text)
  use encrypted <- column(bool)
  row(#(account, encrypted))
}

@external(erlang, "driver_login_probe_ffi", "first_reply")
fn first_reply(
  port: Int,
  startup: BitArray,
  method: Negotiation,
  ca: String,
) -> Result(#(BitArray, BitArray), String)

@external(erlang, "driver_fake_server_ffi", "start_challenge")
fn start_challenge(
  encrypted: Bool,
  methods: BitArray,
) -> Result(#(Int, Challenge), String)

@external(erlang, "driver_fake_server_ffi", "check_exchange")
fn check_exchange(challenge: Challenge) -> Result(#(String, Int), String)
