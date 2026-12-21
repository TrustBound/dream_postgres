//// Observe complete SCRAM logins over a private loopback socket.
//// A successful server uses its known test string, independent of the
//// application input. Only a length or a typed failure leaves the peer.

import dream_errors.{get_cause}
import dream_postgres/config.{
  NoCertificateCheck, TlsOff, TlsRequired, database, default_config, host,
  password, tls, user,
}
import dream_postgres/error.{
  ConnectFailed, ScramFailed, ServerNonceMismatch, TlsAlert, TlsFailed,
}
import dream_postgres/listener.{start_listener, stop_listener}
import dream_postgres/server_text.{start_connection, stop_connection}
import fixtures/protocol_peer.{observe_connection}
import fixtures/server_pools.{config}
import gleam/erlang/reference.{type Reference}
import gleam/result.{map_error, try}
import gleam/string.{inspect}

/// Server choices for a real authentication exchange.
pub type Profile {
  /// Compare each byte of a protocol 3.0 login on a TCP peer.
  Startup(BitArray, BitArray, BitArray, BitArray)
  /// Send AuthenticationOk in place of the server signature.
  EarlySuccess
  /// SCRAM with no TLS.
  Plain
  /// TLS with a server which only offers the non-PLUS mechanism.
  Unbound
  /// TLS and the actual server certificate in SCRAM-SHA-256-PLUS.
  Bound
  /// Append an optional extension to the challenge.
  ExtendFirst
  /// Append an optional extension to the server signature.
  ExtendFinal
  /// Send the longest accepted server nonce.
  LongNonce
  /// Verify the longest nonce with the plaintext GS2 header.
  LongPlain
  /// Return the client's own nonce without adding bytes.
  EchoNonce
  /// The certificate signature uses SHA-1. Binding must use SHA-256.
  RsaLegacy
  /// Use SHA-384 from the PSS parameters.
  RsaPss
  /// An RSA issuer signs with SHA-224.
  RsaShort
  /// An ECDSA issuer signs with SHA-224.
  EcShort
  /// An ECDSA issuer signs with SHA-384.
  EcLong
  /// Ed25519 has no separate digest for channel binding.
  EdIssuer
}

/// Read the public failure when the server omits its signature.
pub fn read_early_success() {
  use #(port, _) <- try(start_fixture(EarlySuccess, "fixture"))
  observe_connection(connection(port, EarlySuccess, "fixture"), "")
}

/// Open a UTF-8 listener against a peer checking the startup frames.
pub fn check_startup(profile, secret) {
  use #(port, reference) <- try(start_fixture(profile, ""))
  use listener <- try(
    start_listener(startup_settings(port, secret)) |> map_error(inspect),
  )
  stop_listener(listener)
  read_exchange(reference)
}

/// Open a server-text session with the caller's options.
pub fn check_options(profile, options) {
  use #(port, reference) <- try(start_fixture(profile, ""))
  use session <- try(
    start_connection(startup_settings(port, ""), options:) |> map_error(inspect),
  )
  stop_connection(session)
  read_exchange(reference)
}

/// Authenticate and require that the application sends Terminate on close.
pub fn verify_login(profile, input, expected) {
  use #(port, reference) <- try(start_fixture(profile, expected))
  let settings = connection(port, profile, input)
  use listener <- try(start_listener(settings) |> map_error(inspect))
  stop_listener(listener)
  read_exchange(reference)
}

/// OTP can reject this issuer signature before it exposes a certificate.
/// If the handshake succeeds, the peer requires the complete SHA-224 binding.
pub fn check_short_signature() {
  use #(port, reference) <- try(start_fixture(EcShort, "fixture"))
  case start_listener(connection(port, EcShort, "fixture")) {
    Ok(listener) -> {
      stop_listener(listener)
      use size <- try(read_exchange(reference))
      Ok(size == 178)
    }
    Error(failure) -> check_alert(get_cause(failure).reason)
  }
}

/// Check the nonce in the public error against the one the peer received.
pub fn check_echo() {
  use #(port, reference) <- try(start_fixture(EchoNonce, "fixture"))
  use reason <- try(observe_connection(
    connection(port, EchoNonce, "fixture"),
    "",
  ))
  use nonce <- try(read_echo(reference))
  case reason {
    ConnectFailed(ScramFailed(ServerNonceMismatch(actual))) ->
      Ok(actual == nonce)
    other -> Error("Expected a nonce mismatch, got " <> inspect(other))
  }
}

/// The empty text is a missing password at the application boundary.
pub fn read_missing() {
  use #(port, _reference) <- try(start_fixture(Plain, ""))
  observe_connection(connection(port, Plain, ""), "")
}

/// Omit the password entirely and reach the server's SCRAM salt challenge.
pub fn read_unconfigured() {
  use #(port, _reference) <- try(start_fixture(Plain, ""))
  let settings =
    default_config()
    |> host("127.0.0.1")
    |> config.port(port)
    |> user("fixture,=user")
    |> database("shop")
    |> tls(TlsOff)
  observe_connection(settings, "")
}

/// Reject a real TLS peer with an unsupported certificate signature.
pub fn read_unsupported_certificate() {
  use #(port, _reference) <- try(start_fixture(EdIssuer, "fixture"))
  observe_connection(connection(port, EdIssuer, "fixture"), "")
}

fn check_alert(reason) {
  case reason {
    ConnectFailed(TlsFailed(TlsAlert("illegal_parameter"))) -> Ok(True)
    other -> Error(inspect(other))
  }
}

fn startup_settings(port, secret) {
  config(port) |> user("ada") |> database("shop") |> password(secret)
}

fn connection(port, profile, secret) {
  let base =
    config(port)
    |> host("127.0.0.1")
    |> user("fixture,=user")
    |> password(secret)
  case profile {
    Bound
    | Unbound
    | LongNonce
    | RsaLegacy
    | RsaPss
    | RsaShort
    | EcShort
    | EcLong
    | EdIssuer -> base |> tls(TlsRequired(NoCertificateCheck, False))
    _ -> base
  }
}

@external(erlang, "driver_fake_server_ffi", "start_fixture")
fn start_fixture(
  profile: Profile,
  expected: String,
) -> Result(#(Int, Reference), String)

@external(erlang, "driver_fake_server_ffi", "read_exchange")
fn read_exchange(reference: Reference) -> Result(Int, String)

@external(erlang, "driver_fake_server_ffi", "read_echo")
fn read_echo(reference: Reference) -> Result(String, String)
