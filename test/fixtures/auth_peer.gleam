//// Observe complete SCRAM logins over a private loopback socket.
//// A successful server uses its known test string, independent of the
//// application input. Only a length or a typed failure leaves the peer.

import dream_postgres/config.{
  NoCertificateCheck, TlsRequired, host, password, tls, user,
}
import dream_postgres/error.{ConnectFailed, ScramFailed, ServerNonceMismatch}
import dream_postgres/listener.{start_listener, stop_listener}
import fixtures/protocol_peer.{observe_connection}
import fixtures/server_pools.{config}
import gleam/erlang/reference.{type Reference}
import gleam/result.{map_error, try}
import gleam/string.{inspect}

/// Server choices for a real authentication exchange.
pub type Profile {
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
  /// Return the client's own nonce without adding bytes.
  EchoNonce
}

/// Authenticate and require that the application sends Terminate on close.
pub fn verify_login(profile, input, expected) {
  use #(port, reference) <- try(start_fixture(profile, expected))
  let settings = connection(port, profile, input)
  use listener <- try(start_listener(settings) |> map_error(inspect))
  stop_listener(listener)
  read_exchange(reference)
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

fn connection(port, profile, secret) {
  let base =
    config(port)
    |> host("127.0.0.1")
    |> user("fixture,=user")
    |> password(secret)
  case profile {
    Bound | Unbound | LongNonce ->
      base |> tls(TlsRequired(NoCertificateCheck, False))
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
