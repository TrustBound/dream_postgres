//// The challenge offered by a disposable local server and the transport
//// that PostgreSQL reports for an authenticated public client.

import dream_postgres/codec.{bool, text}
import dream_postgres/config.{
  type Config, AuthorityCertificates, CheckAuthorityAndHost, TlsRequired,
  get_connection_settings, password, set_pool_size, tls, user,
}
import dream_postgres/pool.{start_pool, stop_pool}
import dream_postgres/query.{one, query}
import dream_postgres/row.{column, row}
import driver/servers.{database, server_without_tls}
import driver/test_files.{read_pem_certificate}
import fixtures/driver_tls.{certificate_authority}
import fixtures/login_message_bytes.{startup_message_bytes}
import fixtures/server_pools.{config}
import gleam/result.{map_error, try}
import gleam/string.{inspect}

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
