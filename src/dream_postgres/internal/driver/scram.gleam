//// The client side of the SASL mechanisms SCRAM-SHA-256 and
//// SCRAM-SHA-256-PLUS (RFC 5802, RFC 7677), as pure functions.
////
//// An exchange has three steps:
////
//// 1. `client_first` gives the client-first-message.
//// 2. `client_final` reads the server-first-message and gives the
////    client-final-message, with the client's proof.
//// 3. `verify_server_final` reads the server-final-message and checks the
////    server's signature, which proves that the server knows the password's
////    key.
////
//// No value of this module holds the password: `client_final` takes it and
//// keeps only the server signature that it expects.
////
//// This module is internal to Dream Postgres.

import dream_postgres/internal/driver/crypto.{
  Sha256, apply_exclusive_or, create_pbkdf2_hmac, hash, hmac,
  is_equal_in_constant_time,
}
import dream_postgres/internal/driver/saslprep.{
  EmptyAfterMapping, InvalidBidirectionalText, ProhibitedCodePoint, saslprep,
}
import gleam/bit_array.{base64_decode, base64_encode, byte_size, to_string}
import gleam/bool.{guard}
import gleam/int.{parse}
import gleam/result.{map, replace_error, try}
import gleam/string.{replace, split, starts_with}

/// The channel binding of an exchange: the gs2-header of RFC 5802 section
/// 7.
pub type ChannelBinding {
  /// `n`: the client does not use channel binding, because it has no TLS
  /// or the caller turned channel binding off.
  ClientWithoutChannelBinding
  /// `y`: the client can bind to the channel, but the server did not offer
  /// a mechanism that does.
  ServerWithoutChannelBinding
  /// `p=tls-server-end-point`: the exchange binds to the TLS connection,
  /// with the hash of the server's certificate (RFC 5929 section 4.1).
  ServerEndPoint(certificate_hash: BitArray)
}

/// Why `client_final` refuses the server-first-message.
pub type ServerFirstError {
  /// The server nonce has `length` bytes, more than
  /// `longest_server_nonce`, so the client-final-message would not fit in
  /// `longest_sasl_message`.
  ServerNonceTooLong(length: Int)
  /// The server-first-message does not have the form
  /// `r=<nonce>,s=<salt>,i=<iteration count>`, with optional extensions
  /// after it (RFC 5802 section 7).
  InvalidServerFirstMessage(message: BitArray)
  /// The server-first-message starts with the reserved attribute `m=`. RFC
  /// 5802 section 5.1 says that a client must then fail the exchange.
  MandatoryExtension(attribute: String)
  /// The server's nonce does not start with the client's nonce, or adds
  /// nothing to it.
  ServerNonceMismatch(server_nonce: String)
  /// The salt is not base64.
  InvalidSalt(salt: String)
  /// The iteration count is not a whole number of 1 or more.
  InvalidIterationCount(iteration_count: String)
}

/// Why `verify_server_final` refuses the server-final-message.
pub type ServerFinalError {
  /// The server-final-message is not `v=<signature>` or `e=<error>`, with
  /// optional extensions after it.
  InvalidServerFinalMessage(message: BitArray)
  /// The server ended the exchange with an error (`e=`), for example
  /// `invalid-proof`.
  ServerReportedError(error: String)
  /// The server's signature is not the one that the password's key gives,
  /// so the server does not know the key.
  ServerSignatureMismatch
}

/// The client-first-message, and what the next step needs from it.
pub opaque type ClientFirst {
  ClientFirst(
    gs2_header: String,
    bare_message: String,
    client_nonce: String,
    channel_binding: ChannelBinding,
  )
}

/// The client-final-message, and the server signature that it expects.
pub opaque type ClientFinal {
  ClientFinal(message: String, server_signature: BitArray)
}

/// The values of a server-first-message.
type ServerChallenge {
  ServerChallenge(nonce: String, salt: BitArray, iteration_count: Int)
}

/// The length in bytes of a SHA-256 key and of each SCRAM-SHA-256 proof.
const key_length = 32

/// The longest SASL message, in bytes, that a PostgreSQL server reads:
/// 1024. The limit counts the length field (4 bytes) and the body of a
/// SASLInitialResponse or a SASLResponse, not the message type byte `p`.
///
/// PostgreSQL reads each SASL message with `pq_getmessage`, which refuses a
/// length field below 4 or above the limit before it takes away the 4
/// bytes of the field itself (`src/backend/libpq/pqcomm.c:1233` on
/// REL_16_STABLE, `:1220` on master). The limit is
/// `PG_MAX_SASL_MESSAGE_LENGTH`, 1024, on each supported branch:
///
/// - REL_16_STABLE and REL_17_STABLE: `src/backend/libpq/auth-sasl.c:29`,
///   used at `:106`.
/// - REL_18_STABLE: `src/include/libpq/sasl.h:35`. `auth-sasl.c:98` reads
///   `mech->max_message_length`, which `auth-scram.c:119` sets to
///   `PG_MAX_SASL_MESSAGE_LENGTH`.
/// - master: `src/include/libpq/sasl.h:36`, `auth-sasl.c:104`,
///   `auth-scram.c:119`.
pub const longest_sasl_message = 1024

/// The length field of a message, in bytes. It counts itself.
pub const length_field_bytes = 4

/// The gs2-header of SCRAM-SHA-256-PLUS (RFC 5802 section 7): the longest
/// gs2-header that the driver sends, 24 bytes.
pub const server_end_point_header = "p=tls-server-end-point,,"

/// The longest channel binding data, in bytes: 64, a SHA-512 hash of the
/// server certificate. SHA-512 is the longest hash function of
/// `channel_binding.server_end_point_hash`.
pub const longest_certificate_hash = 64

/// The attribute before the server nonce in the client-final-message.
const nonce_attribute = ",r="

/// The attribute before the channel binding in the client-final-message.
const channel_binding_attribute = "c="

/// The attribute before the proof in the client-final-message.
const proof_attribute = ",p="

/// The longest server nonce, in bytes, that `client_final` accepts: 848.
///
/// The server nonce goes again into the client-final-message, which the
/// SASLResponse carries. The SASLResponse is the type byte `p`, then the
/// length field and the client-final-message
/// `c=<base64 of the gs2-header and the channel binding data>,r=<server
/// nonce>,p=<base64 of the proof>`. The longest one binds to the channel
/// with a SHA-512 hash:
///
/// - 4 bytes: the length field, which counts itself
/// - 2 bytes: `c=`
/// - 120 bytes: the base64 of the 24 bytes of `p=tls-server-end-point,,`
///   and the 64 bytes of the hash
/// - 3 bytes: `,r=`
/// - the server nonce
/// - 3 bytes: `,p=`
/// - 44 bytes: the base64 of the 32 bytes of the SHA-256 proof
///
/// So `longest_sasl_message` (1024) leaves 1024 - 176 = 848 bytes for the
/// server nonce. A longer server nonce makes a SASLResponse that the
/// server refuses, so the login does not send it.
///
/// The limit is on the server nonce, not on the whole
/// server-first-message: the salt, the iteration count and any extensions
/// after them have no limit in RFC 5802, and PostgreSQL takes the salt
/// from the stored secret, which can have any length. Only the server
/// nonce goes back to the server.
pub fn longest_server_nonce() -> Int {
  let channel_binding_input =
    string.byte_size(server_end_point_header) + longest_certificate_hash
  longest_sasl_message
  - length_field_bytes
  - string.byte_size(channel_binding_attribute)
  - get_base64_length(channel_binding_input)
  - string.byte_size(nonce_attribute)
  - string.byte_size(proof_attribute)
  - get_base64_length(key_length)
}

/// The number of characters of the padded base64 of `bytes` bytes: 4 for
/// each 3 bytes or part of 3 bytes (RFC 4648 section 4).
///
/// ## Parameters
///
/// - `bytes`: the number of bytes, 0 or more
///
/// ## Returns
///
/// The number of base64 characters.
pub fn get_base64_length(bytes: Int) -> Int {
  { bytes + 2 } / 3 * 4
}

/// The most bytes whose padded base64 has `characters` characters or
/// fewer: 3 bytes for each 4 characters.
///
/// ## Parameters
///
/// - `characters`: the number of base64 characters, 0 or more
///
/// ## Returns
///
/// The number of bytes.
pub fn get_longest_base64_input(characters: Int) -> Int {
  characters / 4 * 3
}

/// The client-first-message-bare before the nonce: `n=`, the user name as
/// a saslname, and `,r=` (RFC 5802 section 7).
///
/// ## Parameters
///
/// - `user_name`: the user name of the message
///
/// ## Returns
///
/// The start of the client-first-message-bare, for example `n=,r=` for
/// the empty user name.
pub fn get_bare_message_before_nonce(user_name: String) -> String {
  "n=" <> format_sasl_name(user_name) <> ",r="
}

/// Starts an exchange.
///
/// ## Parameters
///
/// - `user_name`: the user name of the message. PostgreSQL ignores it and
///   uses the user of the StartupMessage, so libpq sends the empty name.
/// - `client_nonce`: random bytes from `crypto:strong_rand_bytes/1`, 18 or
///   more, new for each exchange. The message holds them as base64.
///   `login.client_nonce` keeps them to `login.longest_client_nonce()`.
/// - `channel_binding`: the channel binding of the exchange
///
/// ## Returns
///
/// The client-first-message and what the next step needs.
pub fn client_first(
  user_name: String,
  client_nonce: BitArray,
  channel_binding: ChannelBinding,
) -> ClientFirst {
  let nonce = base64_encode(client_nonce, True)
  ClientFirst(
    gs2_header: get_gs2_header(channel_binding),
    bare_message: get_bare_message_before_nonce(user_name) <> nonce,
    client_nonce: nonce,
    channel_binding:,
  )
}

/// Gives the bytes of the client-first-message, for a SASLInitialResponse.
///
/// ## Parameters
///
/// - `first`: the result of `client_first`
///
/// ## Returns
///
/// The gs2-header and the client-first-message-bare.
pub fn format_client_first_message(first: ClientFirst) -> BitArray {
  <<first.gs2_header:utf8, first.bare_message:utf8>>
}

/// Reads the server-first-message and makes the client-final-message.
///
/// The password goes through SASLprep. When SASLprep refuses it, the
/// password is used as given, as PostgreSQL does: libpq's
/// `scram_init` and `pg_fe_scram_build_secret`
/// (`src/interfaces/libpq/fe-auth-scram.c`) and the server's
/// `src/backend/libpq/auth-scram.c` all fall back to the raw password, so
/// the key matches the one that the server stored.
///
/// ## Parameters
///
/// - `first`: the result of `client_first`
/// - `password`: the password
/// - `server_first_message`: the data of the server's SASLContinue
///
/// ## Returns
///
/// - `Ok(ClientFinal)`: the client-final-message and the server signature
///   to expect
/// - `Error(ServerFirstError)`: the server nonce is longer than
///   `longest_server_nonce`, or the message is not valid
pub fn get_client_final(
  first: ClientFirst,
  password: String,
  server_first_message: BitArray,
) -> Result(ClientFinal, ServerFirstError) {
  use text <- try(
    to_string(server_first_message)
    |> replace_error(InvalidServerFirstMessage(server_first_message)),
  )
  use challenge <- try(parse_server_first(text, server_first_message))
  use _ <- try(validate_nonce_length(challenge.nonce))
  use _ <- try(validate_nonce(challenge.nonce, first.client_nonce))
  let binding = base64_encode(get_channel_binding_input(first), True)
  let without_proof =
    channel_binding_attribute <> binding <> nonce_attribute <> challenge.nonce
  let authentication_message = <<
    first.bare_message:utf8,
    ",",
    text:utf8,
    ",",
    without_proof:utf8,
  >>
  Ok(format_final_message(
    password,
    challenge,
    without_proof,
    authentication_message,
  ))
}

/// Gives the bytes of the client-final-message, for a SASLResponse.
///
/// ## Parameters
///
/// - `final`: the result of `client_final`
///
/// ## Returns
///
/// The client-final-message, with the proof.
pub fn format_client_final_message(final: ClientFinal) -> BitArray {
  <<final.message:utf8>>
}

/// Reads the server-final-message and checks the server's signature.
///
/// ## Parameters
///
/// - `final`: the result of `client_final`
/// - `server_final_message`: the data of the server's SASLFinal
///
/// ## Returns
///
/// - `Ok(Nil)`: the signature is the expected one, so the server knows the
///   password's key
/// - `Error(ServerFinalError)`: the server sent an error, a signature that is
///   wrong, or a message that is not valid
pub fn validate_server_final(
  final: ClientFinal,
  server_final_message: BitArray,
) -> Result(Nil, ServerFinalError) {
  let attributes = to_string(server_final_message) |> map(split(_, ","))
  validate_server_attributes(attributes, final, server_final_message)
}

fn get_gs2_header(channel_binding: ChannelBinding) -> String {
  case channel_binding {
    ClientWithoutChannelBinding -> "n,,"
    ServerWithoutChannelBinding -> "y,,"
    ServerEndPoint(_) -> server_end_point_header
  }
}

/// The input of the `c=` attribute: the gs2-header, then the channel
/// binding data when the exchange binds to the channel.
fn get_channel_binding_input(first: ClientFirst) -> BitArray {
  case first.channel_binding {
    ServerEndPoint(certificate_hash:) -> <<
      first.gs2_header:utf8,
      certificate_hash:bits,
    >>
    ClientWithoutChannelBinding | ServerWithoutChannelBinding -> <<
      first.gs2_header:utf8,
    >>
  }
}

/// A saslname of RFC 5802 section 7: `=` becomes `=3D` and `,` becomes
/// `=2C`.
fn format_sasl_name(user_name: String) -> String {
  user_name
  |> replace("=", "=3D")
  |> replace(",", "=2C")
}

fn parse_server_first(
  text: String,
  message: BitArray,
) -> Result(ServerChallenge, ServerFirstError) {
  case split(text, ",") {
    ["m=" <> _, ..] -> Error(MandatoryExtension(text))
    ["r=" <> nonce, "s=" <> salt, "i=" <> iteration_count, ..] ->
      get_server_challenge(nonce, salt, iteration_count)
    _ -> Error(InvalidServerFirstMessage(message))
  }
}

fn get_server_challenge(
  nonce: String,
  salt: String,
  iteration_count: String,
) -> Result(ServerChallenge, ServerFirstError) {
  use salt_bytes <- try(base64_decode(salt) |> replace_error(InvalidSalt(salt)))
  use count <- try(parse_iteration_count(iteration_count))
  Ok(ServerChallenge(nonce:, salt: salt_bytes, iteration_count: count))
}

fn parse_iteration_count(text: String) -> Result(Int, ServerFirstError) {
  case parse(text) {
    Ok(count) if count >= 1 -> Ok(count)
    Ok(_) | Error(Nil) -> Error(InvalidIterationCount(text))
  }
}

fn validate_nonce_length(
  server_nonce: String,
) -> Result(Nil, ServerFirstError) {
  let length = string.byte_size(server_nonce)
  use <- guard(length > longest_server_nonce(), {
    Error(ServerNonceTooLong(length))
  })
  Ok(Nil)
}

fn validate_nonce(
  server_nonce: String,
  client_nonce: String,
) -> Result(Nil, ServerFirstError) {
  let extends_client_nonce =
    starts_with(server_nonce, client_nonce)
    && string.byte_size(server_nonce) > string.byte_size(client_nonce)
  use <- guard(!extends_client_nonce, Error(ServerNonceMismatch(server_nonce)))
  Ok(Nil)
}

/// The keys of RFC 5802 section 3, the proof, and the server signature.
fn format_final_message(
  password: String,
  challenge: ServerChallenge,
  without_proof: String,
  authentication_message: BitArray,
) -> ClientFinal {
  let salted_password =
    create_pbkdf2_hmac(
      Sha256,
      get_scram_password(password),
      challenge.salt,
      challenge.iteration_count,
      key_length,
    )
  let client_key = hmac(Sha256, salted_password, <<"Client Key">>)
  let stored_key = hash(Sha256, client_key)
  let client_signature = hmac(Sha256, stored_key, authentication_message)
  let proof = apply_exclusive_or(client_key, client_signature)
  let server_key = hmac(Sha256, salted_password, <<"Server Key">>)
  ClientFinal(
    message: without_proof <> proof_attribute <> base64_encode(proof, True),
    server_signature: hmac(Sha256, server_key, authentication_message),
  )
}

/// The password that SCRAM hashes: the SASLprep form, or the password as
/// given when SASLprep refuses it, as PostgreSQL does (see
/// `client_final`). The refusal is not an error of the login.
fn get_scram_password(password: String) -> String {
  case saslprep(password) {
    Ok(prepared) -> prepared
    Error(EmptyAfterMapping)
    | Error(ProhibitedCodePoint(..))
    | Error(InvalidBidirectionalText) -> password
  }
}

fn validate_signature(
  final: ClientFinal,
  signature: String,
  message: BitArray,
) -> Result(Nil, ServerFinalError) {
  case base64_decode(signature) {
    Ok(received) -> compare_signature(received, final.server_signature)
    Error(Nil) -> Error(InvalidServerFinalMessage(message))
  }
}

fn compare_signature(
  received: BitArray,
  expected: BitArray,
) -> Result(Nil, ServerFinalError) {
  let same =
    byte_size(received) == byte_size(expected)
    && is_equal_in_constant_time(received, expected)
  use <- guard(!same, Error(ServerSignatureMismatch))
  Ok(Nil)
}

fn validate_server_attributes(
  attributes: Result(List(String), Nil),
  final: ClientFinal,
  server_final_message: BitArray,
) {
  case attributes {
    Ok(["v=" <> signature, ..]) ->
      validate_signature(final, signature, server_final_message)
    Ok(["e=" <> error, ..]) -> Error(ServerReportedError(error))
    _ -> Error(InvalidServerFinalMessage(server_final_message))
  }
}
