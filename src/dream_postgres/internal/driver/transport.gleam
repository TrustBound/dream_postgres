//// Opens, reads, writes and closes the socket to a PostgreSQL server, over
//// TCP and TLS, with OTP's `gen_tcp` and `ssl`. This is the only driver
//// module that does IO.
////
//// The TLS settings follow libpq's `sslmode` and `sslnegotiation` (the
//// PostgreSQL documentation, "Database Connection Control Functions" and
//// "SSL Support"):
////
//// | libpq                         | `Tls`                                              |
//// |-------------------------------|----------------------------------------------------|
//// | `disable`                     | `NoTls`                                            |
//// | `prefer`                      | `PreferTls`                                        |
//// | `require`                     | `RequireTls(NoCertificateCheck, _)`                |
//// | `require` with a root CA file | `RequireTls(CheckAuthority(_), _)`                 |
//// | `verify-ca`                   | `RequireTls(CheckAuthority(_), _)`                 |
//// | `verify-full`                 | `RequireTls(CheckAuthorityAndHost(_), _)`          |
//// | `sslnegotiation=direct`       | `RequireTls(_, DirectNegotiation)`                 |
////
//// libpq allows direct negotiation only with `require` or stronger, so a
//// weaker mode cannot fall back to plain text. The `Tls` type cannot hold
//// direct negotiation with `PreferTls`. libpq's `allow` (plain text first,
//// then TLS) needs a failed login to decide, so it is not a transport
//// setting.
////
//// Every failure of the connect is a typed `TransportError`, and every
//// failed setup step closes the socket before it returns. A call on an
//// open connection fails with a typed `SendError`, `ReceiveError` or
//// `SocketError`.
////
//// This module is internal to Dream Postgres.

import dream_postgres/internal/driver/deadline.{type Deadline, get_bounded_wait}
import dream_postgres/internal/driver/decode.{deserialize_ssl_answer}
import dream_postgres/internal/driver/encode.{ssl_request}
import dream_postgres/internal/driver/message.{
  Decoded, EncryptionAccepted, EncryptionErrorResponse, EncryptionRefused,
  NeedMoreBytes, UnknownAnswer,
}
import gleam/bool.{guard}
import gleam/dynamic.{type Dynamic}
import gleam/erlang/atom.{type Atom}
import gleam/list.{all}
import gleam/option.{type Option, None, from_result}
import gleam/pair.{new}
import gleam/result.{map, map_error, try}
import gleam/string.{to_utf_codepoints, utf_codepoint_to_int}

/// A host and a port that a TCP connect can take. Make one with `address`.
pub opaque type Address {
  Address(host: String, port: Int)
}

/// Why a host or a port cannot be used.
pub type AddressError {
  /// The host is empty, or holds a space, a control character or a
  /// character outside ASCII. `gen_tcp:connect` exits for such a host.
  InvalidHost(host: String)
  /// The port is outside 1 to 65535.
  InvalidPort(port: Int)
}

/// Where the CA certificates for a certificate check come from. The
/// caller's file or list replaces the system list: the system list is read
/// only for `SystemAuthorities`.
pub type Authorities {
  /// The CA certificates of the operating system.
  SystemAuthorities
  /// A PEM file of CA certificates.
  AuthorityFile(path: String)
  /// CA certificates as DER bytes.
  AuthorityCertificates(certificates: List(BitArray))
}

/// What the client checks of the server's certificate.
pub type CertificateCheck {
  /// No check: libpq's `require`. The connection is encrypted, but any
  /// server can answer.
  NoCertificateCheck
  /// A trusted CA signed the certificate: libpq's `verify-ca`.
  CheckAuthority(authorities: Authorities)
  /// A trusted CA signed the certificate, and it names the host: libpq's
  /// `verify-full`.
  CheckAuthorityAndHost(authorities: Authorities)
}

/// How the client starts TLS.
pub type TlsNegotiation {
  /// Send an SSLRequest, and start TLS after the server answers `S`.
  PostgresNegotiation
  /// Start TLS at once, with ALPN `postgresql`. PostgreSQL 17 and later
  /// accept it.
  DirectNegotiation
}

/// Whether the connection uses TLS.
pub type Tls {
  /// Plain TCP: libpq's `disable`.
  NoTls
  /// TLS when the server accepts it, with no certificate check, and plain
  /// TCP when the server refuses it or TLS fails: libpq's `prefer`.
  PreferTls
  /// TLS, or no connection.
  RequireTls(check: CertificateCheck, negotiation: TlsNegotiation)
}

/// Everything that `connect` needs.
pub type TransportConfig {
  TransportConfig(
    address: Address,
    tls: Tls,
    /// The longest time for the TCP connect, the TLS answer and the TLS
    /// handshake, each. The deadline that `connect` gets can cut each of
    /// them shorter.
    connect_timeout_milliseconds: Int,
    /// The longest time that one send may wait while the server reads
    /// nothing. After it, the send fails with `SendTimedOut` and the
    /// socket closes, so a stuck server never blocks its owner.
    send_timeout_milliseconds: Int,
  )
}

/// Why a TLS handshake failed.
pub type TlsFailure {
  /// The certificate does not name the host.
  HostNameMismatch
  /// No trusted CA signed the certificate.
  UnknownAuthority
  /// The certificate has expired.
  CertificateExpired
  /// The CA file could not be read: the reason is the OS error, for
  /// example `enoent`.
  AuthorityFileUnreadable(path: String, reason: String)
  /// The CA file holds no certificate.
  AuthorityFileEmpty(path: String)
  /// Any other failure: the name of the TLS alert or of the check, for
  /// example `handshake_failure`.
  OtherTlsFailure(reason: String)
}

/// Why the transport failed.
pub type TransportError {
  /// Nothing listens on the port.
  ConnectRefused
  /// The TCP connect took longer than the timeout.
  ConnectTimedOut
  /// The host name has no address.
  DnsLookupFailed(host: String)
  /// The TLS handshake failed.
  TlsFailed(reason: TlsFailure)
  /// The server answered `N` to the SSLRequest, and the settings require
  /// TLS.
  ServerRefusedTls
  /// The server answered the SSLRequest with an ErrorResponse. Its text is
  /// not kept: the server is not yet authenticated (CVE-2024-10977).
  TlsRequestAnsweredWithError
  /// The answer to the SSLRequest was not `S`, `N` or `E`.
  UnexpectedTlsAnswer(answer_byte: Int)
  /// The server sent bytes after its `S` and before the TLS handshake.
  /// They did not come over TLS, so the connection is refused
  /// (CVE-2021-23222).
  BytesBeforeTls
  /// The server closed the connection during the connect.
  ConnectClosed
  /// The connection was reset during the connect, for example by a proxy
  /// or a firewall.
  ConnectReset
  /// Any other OS error of the connect: its name, for example
  /// `ehostunreach`.
  ConnectUnlisted(reason: String)
}

/// Why a socket of an open connection failed.
pub type SocketError {
  /// The server or the network closed the connection.
  SocketClosed
  /// The connection was reset, for example by a proxy or a firewall.
  ConnectionReset
  /// The TLS layer sent or got an alert, for example `bad_record_mac`.
  TlsAlertRaised(alert: String)
  /// Any other OS error: its name, for example `ehostunreach`.
  Unlisted(reason: String)
}

/// Why `send` failed.
pub type SendError {
  /// The server read nothing for the send timeout. The socket is closed.
  SendTimedOut
  /// The socket failed.
  SendFailed(error: SocketError)
}

/// Why `receive` failed.
pub type ReceiveError {
  /// No bytes came within the timeout.
  ReceiveTimedOut
  /// The socket failed.
  ReceiveFailed(error: SocketError)
}

/// An open connection, plain or over TLS.
pub opaque type Connection {
  PlainConnection(socket: TcpSocket)
  TlsConnection(socket: TlsSocket)
}

type TcpSocket

type TlsSocket

/// The reason of a failed socket call, as the FFI reads it.
pub type SocketFailure {
  /// A reason atom of `gen_tcp`, `inet` or `ssl`, for example
  /// `econnreset`, `closed` or `timeout`.
  ReasonAtom(reason: Atom)
  /// A TLS alert that the `ssl` application sent or got, for example
  /// `bad_record_mac`.
  TlsAlert(alert: Atom)
  /// A reason of any other shape, as the VM prints it.
  OtherReason(text: String)
}

/// What the FFI checks of the certificate.
type PeerCheck {
  SkipCheck
  Authority
  AuthorityAndHost
}

/// The answer to an SSLRequest that the connect goes on with.
type TlsAnswer {
  TlsAccepted
  TlsRefused
  TlsAnsweredWithError
}

/// A socket message as the FFI reads it.
type FfiSocketEvent {
  Received(BitArray)
  Ended
  Failed(SocketFailure)
  Other
}

/// What a message to the owner process says about its connection.
pub type SocketEvent {
  /// Bytes from the server.
  BytesReceived(bytes: BitArray)
  /// The server or the network closed the connection.
  SocketEnded
  /// The socket failed, for example with a reset.
  SocketFailed(error: SocketError)
  /// The message is not about this connection: another socket's, or no
  /// socket's.
  NotThisSocket
}

/// The CA list as the FFI takes it.
type AuthorityList {
  System
  Certificates(List(BitArray))
}

/// The settings of one `connect`, and the deadline that each of its
/// blocking steps waits for at most.
type Opening {
  Opening(config: TransportConfig, deadline: Deadline)
}

/// Checks a host and a port before any connect.
///
/// ## Parameters
///
/// - `host`: a host name or an IP address, for example `db.example.com`
/// - `port`: the TCP port, 1 to 65535
///
/// ## Returns
///
/// - `Ok(Address)`: the host and port, ready for `connect`
/// - `Error(AddressError)`: the first of the two that cannot be used
pub fn address(host: String, port: Int) -> Result(Address, AddressError) {
  use <- guard(!is_valid_host(host), Error(InvalidHost(host)))
  use <- guard(port < 1 || port > 65_535, Error(InvalidPort(port)))
  Ok(Address(host:, port:))
}

/// The host of an address.
///
/// ## Parameters
///
/// - `address`: the address
///
/// ## Returns
///
/// The host as `address` got it.
pub fn host(address: Address) -> String {
  address.host
}

/// The port of an address.
///
/// ## Parameters
///
/// - `address`: the address
///
/// ## Returns
///
/// The port as `address` got it.
pub fn port(address: Address) -> Int {
  address.port
}

/// Opens a connection: TCP, then TLS as the settings say.
///
/// ## Parameters
///
/// - `config`: the address, the TLS settings and the timeouts
/// - `deadline`: the end of the setup that this connect is part of. Each
///   blocking step (the TCP connect, the answer to the SSLRequest, the TLS
///   handshake, and the plain connects of `PreferTls`) waits for the
///   connect timeout, or for the time left until the deadline when that is
///   shorter.
///
/// ## Returns
///
/// - `Ok(Connection)`: an open connection, ready for the StartupMessage
/// - `Error(TransportError)`: the step that failed. No socket stays open.
pub fn connect(
  config: TransportConfig,
  deadline: Deadline,
) -> Result(Connection, TransportError) {
  let opening = Opening(config:, deadline:)
  use socket <- try(start_tcp(opening))
  connect_with_tls(config, socket, opening)
}

/// Sends bytes.
///
/// ## Parameters
///
/// - `connection`: an open connection
/// - `bytes`: the bytes to send, for example from `encode`
///
/// ## Returns
///
/// - `Ok(Nil)`: the bytes went to the socket
/// - `Error(SendTimedOut)`: the server read nothing for the send timeout
/// - `Error(SendFailed(error))`: the socket failed
pub fn send(bytes: BitArray, connection: Connection) -> Result(Nil, SendError) {
  case connection {
    PlainConnection(socket:) -> run_tcp_send(socket, bytes)
    TlsConnection(socket:) -> run_tls_send(socket, bytes)
  }
  |> map_error(send_error)
}

/// Waits for bytes, and gives all the bytes that have come.
///
/// ## Parameters
///
/// - `connection`: an open connection
/// - `timeout_milliseconds`: the longest time to wait
///
/// ## Returns
///
/// - `Ok(bytes)`: one or more bytes
/// - `Error(ReceiveTimedOut)`: no byte came in time
/// - `Error(ReceiveFailed(error))`: the socket failed or closed
pub fn receive(
  timeout_milliseconds: Int,
  connection: Connection,
) -> Result(BitArray, ReceiveError) {
  case connection {
    PlainConnection(socket:) -> run_tcp_receive(socket, timeout_milliseconds)
    TlsConnection(socket:) -> run_tls_receive(socket, timeout_milliseconds)
  }
  |> map_error(receive_error)
}

/// Closes the connection. Closing a closed connection does nothing.
///
/// ## Parameters
///
/// - `connection`: the connection to close
///
/// ## Returns
///
/// `Nil`.
pub fn close(connection: Connection) -> Nil {
  case connection {
    PlainConnection(socket:) -> run_tcp_close(socket)
    TlsConnection(socket:) -> run_tls_close(socket)
  }
}

/// The DER bytes of the server's certificate, for SCRAM channel binding.
///
/// ## Parameters
///
/// - `connection`: an open connection
///
/// ## Returns
///
/// - `Some(bytes)`: the certificate of a TLS connection
/// - `None`: a plain connection, which has no certificate
pub fn get_server_certificate(connection: Connection) -> Option(BitArray) {
  case connection {
    PlainConnection(_) -> None
    TlsConnection(socket:) -> get_tls_peer_certificate(socket) |> from_result
  }
}

/// Turns the reason of a failed step of the connect into a typed error:
/// the TCP connect, the send of the SSLRequest, or the wait for its
/// answer.
///
/// ## Parameters
///
/// - `reason`: the failure of `gen_tcp`
/// - `host`: the host of the connect, for a failed DNS lookup
///
/// ## Returns
///
/// The typed error. A timeout is `ConnectTimedOut`, because the connect
/// timeout bounds each of these steps.
///
/// It is public so that its tests can give it each reason directly. No
/// portable real path gives these fallback cases: `enotconn` and `einval`
/// (the spellings of `closed` on some systems only), a reason atom with
/// no case of its own such as `ehostunreach`, a TLS alert (no step of the
/// connect uses TLS), and a reason of another shape. Each of them is
/// `ConnectClosed` or `ConnectUnlisted`.
pub fn connect_error(reason: SocketFailure, host: String) -> TransportError {
  case format_reason_name(reason) {
    "nxdomain" -> DnsLookupFailed(host)
    "timeout" -> ConnectTimedOut
    "econnrefused" -> ConnectRefused
    // A call on a socket that is closed already gives einval or enotconn
    // on some systems, and closed on others.
    "closed" | "enotconn" | "einval" -> ConnectClosed
    "econnreset" -> ConnectReset
    name -> ConnectUnlisted(name)
  }
}

/// Turns the reason of a failed call on an open socket into a typed
/// error.
///
/// ## Parameters
///
/// - `reason`: the failure of `gen_tcp`, `inet` or `ssl`
///
/// ## Returns
///
/// The typed error. A TLS alert is `TlsAlertRaised` with the alert's
/// name, and a reason with no variant of its own is `Unlisted`.
///
/// It is public so that its tests can give it each reason directly. No
/// portable real path gives these fallback cases: `enotconn` and `einval`
/// (the spellings of `closed` on some systems only, `SocketClosed`), a
/// reason atom with no case of its own such as `ehostunreach` (a route
/// that goes away), and a reason of another shape (`Unlisted`).
pub fn create_socket_error(reason: SocketFailure) -> SocketError {
  case reason {
    ReasonAtom(atom) -> format_socket_error_of_name(atom.to_string(atom))
    TlsAlert(alert) -> TlsAlertRaised(atom.to_string(alert))
    OtherReason(text) -> Unlisted(text)
  }
}

/// Asks the socket to send its next bytes to the process that owns the
/// connection, as one message, which `socket_event` reads. After that one
/// message the socket waits for the next call. The owner gets a message
/// at once when the server closes the connection, even while it is idle.
///
/// ## Parameters
///
/// - `connection`: a connection that the calling process owns
///
/// ## Returns
///
/// - `Ok(Nil)`: the next bytes, the close or the error comes as a message
/// - `Error(SocketError)`: the socket failed, for example `SocketClosed`
///   when it is closed already
///
/// A reset by the peer is never an error of this call, also when it came
/// before the call: the socket gives it as a message, which `socket_event`
/// reads as `SocketFailed(ConnectionReset)`. The call only sets the option
/// `{active, once}`. On a socket that is closed already it fails with
/// `einval` for TCP (`prim_inet:ctl_cmd`, which gives `einval` when the
/// port is gone) and `closed` for TLS (`ssl_gen_statem:call`), both
/// `SocketClosed`. The type stays `SocketError` because another reply of
/// the inet driver to the option, which `prim_inet` passes on as an
/// atom, has no proof that it cannot come.
pub fn load_next_message(connection: Connection) -> Result(Nil, SocketError) {
  case connection {
    PlainConnection(socket:) -> run_tcp_receive_next(socket)
    TlsConnection(socket:) -> run_tls_receive_next(socket)
  }
  |> map_error(create_socket_error)
}

/// The bytes that the server sent before a write failed: those that came
/// as messages to the owner and wait in its mailbox, in order. A server
/// that ends a session sends its error and then closes, so a write can
/// fail on the close while the error waits unread in the mailbox. It
/// never waits.
///
/// ## Parameters
///
/// - `connection`: a connection that the calling process owns
///
/// ## Returns
///
/// The bytes, or no bytes when nothing came.
pub fn load_received_bytes(connection: Connection) -> BitArray {
  case connection {
    PlainConnection(socket:) -> run_tcp_received_bytes(socket)
    TlsConnection(socket:) -> run_tls_received_bytes(socket)
  }
}

/// Reads a message that the owner process got, after `receive_next`.
///
/// ## Parameters
///
/// - `connection`: the connection that the message may be about
/// - `message`: any message of the owner's mailbox
///
/// ## Returns
///
/// The event, or `NotThisSocket` for any other message.
pub fn socket_event(message: Dynamic, connection: Connection) -> SocketEvent {
  let event = case connection {
    PlainConnection(socket:) -> get_socket_event_of(message, socket)
    TlsConnection(socket:) -> get_socket_event_of(message, socket)
  }
  create_socket_event(event)
}

@external(erlang, "dream_postgres_transport_ffi", "tcp_connect")
fn run_tcp_connect(
  host: String,
  port: Int,
  timeout: Int,
  send_timeout: Int,
) -> Result(TcpSocket, SocketFailure)

@external(erlang, "dream_postgres_transport_ffi", "tcp_send")
fn run_tcp_send(
  socket: TcpSocket,
  bytes: BitArray,
) -> Result(Nil, SocketFailure)

@external(erlang, "dream_postgres_transport_ffi", "tcp_receive")
fn run_tcp_receive(
  socket: TcpSocket,
  timeout: Int,
) -> Result(BitArray, SocketFailure)

@external(erlang, "dream_postgres_transport_ffi", "tcp_close")
fn run_tcp_close(socket: TcpSocket) -> Nil

@external(erlang, "dream_postgres_transport_ffi", "tls_connect")
fn run_tls_connect(
  socket: TcpSocket,
  check: PeerCheck,
  authorities: AuthorityList,
  server_name: String,
  timeout: Int,
) -> Result(TlsSocket, SocketFailure)

@external(erlang, "dream_postgres_transport_ffi", "tls_send")
fn run_tls_send(
  socket: TlsSocket,
  bytes: BitArray,
) -> Result(Nil, SocketFailure)

@external(erlang, "dream_postgres_transport_ffi", "tls_receive")
fn run_tls_receive(
  socket: TlsSocket,
  timeout: Int,
) -> Result(BitArray, SocketFailure)

@external(erlang, "dream_postgres_transport_ffi", "tls_close")
fn run_tls_close(socket: TlsSocket) -> Nil

@external(erlang, "dream_postgres_transport_ffi", "peer_certificate")
fn get_tls_peer_certificate(socket: TlsSocket) -> Result(BitArray, Atom)

@external(erlang, "dream_postgres_transport_ffi", "tcp_receive_next")
fn run_tcp_receive_next(socket: TcpSocket) -> Result(Nil, SocketFailure)

@external(erlang, "dream_postgres_transport_ffi", "tls_receive_next")
fn run_tls_receive_next(socket: TlsSocket) -> Result(Nil, SocketFailure)

@external(erlang, "dream_postgres_transport_ffi", "tcp_received_bytes")
fn run_tcp_received_bytes(socket: TcpSocket) -> BitArray

@external(erlang, "dream_postgres_transport_ffi", "tls_received_bytes")
fn run_tls_received_bytes(socket: TlsSocket) -> BitArray

@external(erlang, "dream_postgres_transport_ffi", "socket_event")
fn get_socket_event_of(message: Dynamic, socket: socket) -> FfiSocketEvent

@external(erlang, "dream_postgres_transport_ffi", "read_authority_file")
fn load_authority_file(path: String) -> Result(List(BitArray), Atom)

fn is_valid_host(host: String) -> Bool {
  host != "" && all(to_utf_codepoints(host), is_printable_ascii)
}

/// A character from `!` to `~`: ASCII with no space and no control
/// character.
fn is_printable_ascii(character: UtfCodepoint) -> Bool {
  let code = utf_codepoint_to_int(character)
  code > 32 && code < 127
}

/// How long one blocking step of the connect may wait: the connect
/// timeout, or the time left until the deadline when that is shorter.
fn handle_timeout(opening: Opening) -> Int {
  get_bounded_wait(
    opening.deadline,
    opening.config.connect_timeout_milliseconds,
  )
}

fn start_tcp(opening: Opening) -> Result(TcpSocket, TransportError) {
  let Address(host:, port:) = opening.config.address
  run_tcp_connect(
    host,
    port,
    handle_timeout(opening),
    opening.config.send_timeout_milliseconds,
  )
  |> map_error(connect_error(_, host))
}

/// libpq's `prefer`: TLS without a check when the server accepts it, and a
/// new plain connection when the server refuses, answers with an
/// ErrorResponse, or the handshake fails for any reason. libpq documents
/// `prefer` as "first try an SSL connection; if that fails, try a non-SSL
/// connection", so the handshake error is replaced by the plain connection
/// on purpose.
fn start_preferred_tls(
  socket: TcpSocket,
  opening: Opening,
) -> Result(Connection, TransportError) {
  case run_tls_request(socket, opening) {
    Ok(TlsAccepted) -> run_preferred_handshake(socket, opening)
    Ok(TlsRefused) -> Ok(PlainConnection(socket))
    Ok(TlsAnsweredWithError) -> start_plain_connection(socket, opening)
    Error(error) -> stop_with_error(socket, error)
  }
}

fn run_preferred_handshake(
  socket: TcpSocket,
  opening: Opening,
) -> Result(Connection, TransportError) {
  let Address(host:, ..) = opening.config.address
  let timeout = handle_timeout(opening)
  case run_tls_connect(socket, SkipCheck, Certificates([]), host, timeout) {
    Ok(secure) -> Ok(TlsConnection(secure))
    // Only Prefer retries a failed handshake. Open a new connection
    // so TLS bytes can never become part of a plaintext session.
    Error(ReasonAtom(..)) | Error(TlsAlert(..)) | Error(OtherReason(..)) ->
      start_plain_connection(socket, opening)
  }
}

fn start_plain_connection(
  socket: TcpSocket,
  opening: Opening,
) -> Result(Connection, TransportError) {
  run_tcp_close(socket)
  start_tcp(opening) |> map(PlainConnection)
}

fn require_tls(
  socket: TcpSocket,
  check: CertificateCheck,
  opening: Opening,
) -> Result(Connection, TransportError) {
  case run_tls_request(socket, opening) {
    Ok(TlsAccepted) -> start_tls(socket, check, opening)
    Ok(TlsRefused) -> stop_with_error(socket, ServerRefusedTls)
    Ok(TlsAnsweredWithError) ->
      stop_with_error(socket, TlsRequestAnsweredWithError)
    Error(error) -> stop_with_error(socket, error)
  }
}

/// Sends an SSLRequest and reads the one-byte answer. Bytes after an `S`
/// are an error: they came before TLS.
fn run_tls_request(
  socket: TcpSocket,
  opening: Opening,
) -> Result(TlsAnswer, TransportError) {
  // The 8 bytes of the SSLRequest on a new socket fit in its send buffer,
  // so this send cannot wait for its send timeout.
  let host = opening.config.address.host
  use Nil <- try(
    run_tcp_send(socket, ssl_request()) |> map_error(connect_error(_, host)),
  )
  parse_tls_answer(socket, <<>>, opening)
}

fn parse_tls_answer(
  socket: TcpSocket,
  bytes: BitArray,
  opening: Opening,
) -> Result(TlsAnswer, TransportError) {
  case deserialize_ssl_answer(bytes) {
    NeedMoreBytes -> load_tls_answer(socket, bytes, opening)
    Decoded(EncryptionAccepted, <<>>) -> Ok(TlsAccepted)
    Decoded(EncryptionAccepted, _rest) -> Error(BytesBeforeTls)
    Decoded(EncryptionRefused, _rest) -> Ok(TlsRefused)
    Decoded(EncryptionErrorResponse, _rest) -> Ok(TlsAnsweredWithError)
    Decoded(UnknownAnswer(answer_byte), _rest) ->
      Error(UnexpectedTlsAnswer(answer_byte))
  }
}

fn load_tls_answer(
  socket: TcpSocket,
  bytes: BitArray,
  opening: Opening,
) -> Result(TlsAnswer, TransportError) {
  use more <- try(
    run_tcp_receive(socket, handle_timeout(opening))
    |> map_error(connect_error(_, opening.config.address.host)),
  )
  parse_tls_answer(socket, <<bytes:bits, more:bits>>, opening)
}

fn start_tls(
  socket: TcpSocket,
  check: CertificateCheck,
  opening: Opening,
) -> Result(Connection, TransportError) {
  case get_tls_settings(check) {
    Ok(#(peer_check, authorities)) ->
      handshake(socket, peer_check, authorities, opening)
    Error(error) -> stop_with_error(socket, error)
  }
}

fn handshake(
  socket: TcpSocket,
  peer_check: PeerCheck,
  authorities: AuthorityList,
  opening: Opening,
) -> Result(Connection, TransportError) {
  let Address(host:, ..) = opening.config.address
  let timeout = handle_timeout(opening)
  case run_tls_connect(socket, peer_check, authorities, host, timeout) {
    Ok(tls_socket) -> Ok(TlsConnection(tls_socket))
    Error(reason) -> stop_with_error(socket, tls_error(reason))
  }
}

fn get_tls_settings(
  check: CertificateCheck,
) -> Result(#(PeerCheck, AuthorityList), TransportError) {
  case check {
    NoCertificateCheck -> Ok(#(SkipCheck, Certificates([])))
    CheckAuthority(authorities:) ->
      get_authority_list(authorities) |> map(new(Authority, _))
    CheckAuthorityAndHost(authorities:) ->
      get_authority_list(authorities) |> map(new(AuthorityAndHost, _))
  }
}

fn get_authority_list(
  authorities: Authorities,
) -> Result(AuthorityList, TransportError) {
  case authorities {
    SystemAuthorities -> Ok(System)
    AuthorityCertificates(certificates:) -> Ok(Certificates(certificates))
    AuthorityFile(path:) -> get_authority_file(path)
  }
}

fn get_authority_file(path: String) -> Result(AuthorityList, TransportError) {
  case load_authority_file(path) {
    Ok([]) -> Error(TlsFailed(AuthorityFileEmpty(path)))
    Ok(certificates) -> Ok(Certificates(certificates))
    Error(reason) ->
      Error(TlsFailed(AuthorityFileUnreadable(path, atom.to_string(reason))))
  }
}

fn stop_with_error(
  socket: TcpSocket,
  error: TransportError,
) -> Result(a, TransportError) {
  run_tcp_close(socket)
  Error(error)
}

/// The name of a reason: the atom, the TLS alert, or the printed form of
/// a reason of another shape.
fn format_reason_name(reason: SocketFailure) -> String {
  case reason {
    ReasonAtom(name) | TlsAlert(name) -> atom.to_string(name)
    OtherReason(text) -> text
  }
}

fn format_socket_error_of_name(name: String) -> SocketError {
  case name {
    // A call on a socket that is closed already gives einval or enotconn
    // on some systems, and closed on others.
    "closed" | "enotconn" | "einval" -> SocketClosed
    "econnreset" -> ConnectionReset
    name -> Unlisted(name)
  }
}

/// Turns the reason of a failed send into a typed error.
///
/// ## Parameters
///
/// - `reason`: the failure of `gen_tcp:send` or `ssl:send`
///
/// ## Returns
///
/// `SendTimedOut` for a send timeout, else `SendFailed` with the error of
/// `socket_error`.
fn send_error(reason: SocketFailure) -> SendError {
  case format_reason_name(reason) {
    "timeout" -> SendTimedOut
    _other -> SendFailed(create_socket_error(reason))
  }
}

/// Turns the reason of a failed receive into a typed error: `timeout` is
/// `ReceiveTimedOut`, else `ReceiveFailed` with the error of
/// `socket_error`.
fn receive_error(reason: SocketFailure) -> ReceiveError {
  case format_reason_name(reason) {
    "timeout" -> ReceiveTimedOut
    _other -> ReceiveFailed(create_socket_error(reason))
  }
}

/// Turns the reason of a failed TLS handshake into a typed error.
///
/// ## Parameters
///
/// - `reason`: the failed certificate check, or the TLS alert
///
/// ## Returns
///
/// The typed error.
fn tls_error(reason: SocketFailure) -> TransportError {
  case format_reason_name(reason) {
    "hostname_check_failed" -> TlsFailed(HostNameMismatch)
    "unknown_ca" -> TlsFailed(UnknownAuthority)
    "cert_expired" -> TlsFailed(CertificateExpired)
    "closed" -> ConnectClosed
    "timeout" -> ConnectTimedOut
    name -> TlsFailed(OtherTlsFailure(name))
  }
}

fn connect_with_tls(
  config: TransportConfig,
  socket: TcpSocket,
  opening: Opening,
) {
  case config.tls {
    NoTls -> Ok(PlainConnection(socket))
    PreferTls -> start_preferred_tls(socket, opening)
    RequireTls(check:, negotiation: PostgresNegotiation) ->
      require_tls(socket, check, opening)
    RequireTls(check:, negotiation: DirectNegotiation) ->
      start_tls(socket, check, opening)
  }
}

fn create_socket_event(event: FfiSocketEvent) {
  case event {
    Received(bytes) -> BytesReceived(bytes)
    Ended -> SocketEnded
    Failed(reason) -> SocketFailed(create_socket_error(reason))
    Other -> NotThisSocket
  }
}
