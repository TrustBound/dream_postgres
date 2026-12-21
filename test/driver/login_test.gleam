//// The public settings select protocol 3.0. A loopback peer compares the
//// startup bytes and password response, then waits for Terminate.
//// The password is a known fixture string and never a live credential.

import dream_postgres/config.{database, password, user}
import dream_postgres/error.{
  AuthenticationOk, ChannelBindingOfferedWithoutTls, ConnectFailed, EmptyUser,
  InvalidConfig, NegotiateProtocolVersion, ParameterStatus, PasswordRequired,
  PasswordTooLong, ReadyForQuery, ScramFailed, ServerNonceTooLong,
  StartupMessageTooLong, UnexpectedLoginMessage, UnsupportedLoginMethod,
  UnsupportedProtocolVersion, ZeroByteInParameter, ZeroByteInPassword,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import driver/fake_server.{Answer, start_fake_server}
import fixtures/auth_peer.{
  Bound, Plain, Startup, Unbound, check_options, check_startup,
  read_early_success, read_unconfigured, verify_login,
}
import fixtures/login_message_bytes.{
  password_message_bytes, startup_message_bytes,
}
import fixtures/protocol_peer.{
  challenge_failure, config_failure, frame, login_failure, long_password,
  observe_connection,
}
import fixtures/server_pools.{config}
import gleam/bit_array.{byte_size}
import gleam/result.{try}
import gleam/string.{repeat}
import matchers/extract_printed.{extract_printed}
import matchers/not_contain_text.{not_contain_text}

const ready = <<"R", 8:32, 0:32, "Z", 5:32, "I">>

const sasl = <<"R", 23:32, 10:32, "SCRAM-SHA-256", 0, 0>>

const auth_ok = <<"R", 8:32, 0:32>>

const negotiation = <<"v", 12:32, 3:16, 0:16, 0:32>>

/// Login requests and error handling at the client boundary.
pub fn tests() -> TestSuite {
  describe("dream_postgres/internal/driver/login", [
    group("the startup message", startup_tests()),
    group("invalid settings", settings_tests()),
    group("passwords and channel binding", password_tests()),
    group("server messages", message_tests()),
  ])
}

fn startup_tests() {
  [
    startup_test("uses the default application and UTF8", <<>>, <<>>, "", ready),
    startup_test("accepts a 3.0 negotiation", <<>>, <<>>, "", <<
      negotiation:bits,
      ready:bits,
    >>),
    startup_test("accepts a reported unsupported option", <<>>, <<>>, "", <<
      "v",
      14:32,
      3:16,
      0:16,
      1:32,
      "a",
      0,
      ready:bits,
    >>),
    startup_test(
      "accepts key data, parameters and notices",
      <<>>,
      <<>>,
      "",
      startup_reply(),
    ),
    startup_test(
      "answers a cleartext challenge",
      <<"R", 8:32, 3:32>>,
      password_message_bytes("pencil"),
      "pencil",
      ready,
    ),
    startup_test(
      "accepts 65530 password bytes",
      <<"R", 8:32, 3:32>>,
      password_message_bytes(repeat("x", 65_530)),
      repeat("x", 65_530),
      ready,
    ),
    startup_test(
      "answers the MD5 challenge with the fixture hash",
      <<"R", 12:32, 5:32, 1, 2, 3, 4>>,
      password_message_bytes("md5d1b13b8314d3b5545feef5ce8ab91e15"),
      "pencil",
      ready,
    ),
    it("sends options and SQL_ASCII for server text", fn() {
      // Arrange
      let options = "-c search_path=app"
      let bytes =
        startup_message_bytes(0, "ada", [
          #("database", "shop"),
          #("options", options),
          #("application_name", "dream_postgres"),
          #("client_encoding", "SQL_ASCII"),
        ])
      // Act
      let result = check_options(Startup(bytes, <<>>, <<>>, ready), options)
      // Assert
      result
      |> should
      |> be_equal(Ok(0))
      |> or_fail_with("Expected the exact options and encoding")
    }),
  ]
}

fn startup_reply() {
  let status = frame(83, <<"application_name", 0, "dream_postgres", 0>>)
  let key = frame(75, <<13:32, 341:32>>)
  let notice =
    frame(78, <<"SNOTICE", 0, "VNOTICE", 0, "C00000", 0, "Mstartup", 0, 0>>)
  <<
    notice:bits,
    auth_ok:bits,
    status:bits,
    key:bits,
    notice:bits,
    "Z",
    5:32,
    "I",
  >>
}

fn startup_test(name, challenge, response, secret, reply) {
  it(name, fn() {
    // Arrange
    let bytes =
      startup_message_bytes(0, "ada", [
        #("database", "shop"),
        #("application_name", "dream_postgres"),
        #("client_encoding", "UTF8"),
      ])
    // Act
    let result =
      check_startup(Startup(bytes, challenge, response, reply), secret)
    // Assert
    result
    |> should
    |> be_equal(Ok(byte_size(response)))
    |> or_fail_with("Expected the complete login and termination")
  })
}

fn settings_tests() {
  let basic = config(5436)
  [
    setting_test("empty user", user(basic, ""), EmptyUser),
    setting_test(
      "a zero byte in the user",
      user(basic, "a\u{0000}"),
      ZeroByteInParameter("user"),
    ),
    setting_test(
      "a zero byte in the database",
      database(basic, "a\u{0000}"),
      ZeroByteInParameter("database"),
    ),
    setting_test(
      "a zero byte in the password",
      password(basic, "a\u{0000}"),
      ZeroByteInPassword,
    ),
    it("rejects a zero byte in options", fn() {
      // Act
      let result = observe_connection(basic, "a\u{0000}b")
      // Assert
      result
      |> should
      |> be_equal(Ok(InvalidConfig(ZeroByteInParameter("options"))))
      |> or_fail_with("Expected a named parameter error")
    }),
    it(
      "rejects startup beyond the signed length field before serialization",
      fn() {
        // Act
        let result = read_oversize()
        // Assert
        result
        |> should
        |> be_equal(Ok(InvalidConfig(StartupMessageTooLong(2_148_532_316))))
        |> or_fail_with("Expected the full length including each terminator")
      },
    ),
    it("omits the password from printed settings", fn() {
      // Act
      let actual = password(basic, "pencil")
      // Assert
      actual
      |> should
      |> extract_printed
      |> not_contain_text("pencil")
      |> or_fail_with("Expected redacted settings")
    }),
  ]
}

// The public API permits three caller-supplied startup strings. Reuse one
// ref-counted binary for all three. No 2 GiB message should be allocated.
fn read_oversize() {
  // Copy full blocks so the stress case does not monopolize a scheduler
  // with hundreds of millions of single-byte copies.
  let block = repeat_bytes("x", 1_048_576)
  let value = repeat_bytes(block, 683)
  let settings = config(5436) |> user(value) |> database(value)
  observe_connection(settings, value)
}

@external(erlang, "binary", "copy")
fn repeat_bytes(value: String, count: Int) -> String

fn setting_test(name, settings, reason) {
  it(name, fn() {
    // Act
    let actual = config_failure(settings)
    // Assert
    actual
    |> should
    |> be_equal(Ok(InvalidConfig(reason)))
    |> or_fail_with("Expected " <> name)
  })
}

fn password_tests() {
  [
    proof_test("uses SCRAM over TCP", Plain, 110),
    proof_test("selects PLUS when TLS offers binding", Bound, 182),
    proof_test("sends the y flag without PLUS over TLS", Unbound, 110),
    password_test("no cleartext password", <<3:32>>, "cleartext password"),
    password_test("empty MD5 password", <<5:32, 1, 2, 3, 4>>, "MD5"),
    it("no SCRAM password", fn() {
      // Act
      let actual = read_unconfigured()
      // Assert
      actual
      |> should
      |> be_equal(Ok(ConnectFailed(PasswordRequired("SCRAM-SHA-256"))))
      |> or_fail_with("Expected an absent password to stop the client proof")
    }),
    it("refuses one byte beyond the password limit", fn() {
      // Act
      let actual = long_password()
      // Assert
      actual
      |> should
      |> be_equal(Ok(ConnectFailed(PasswordTooLong(65_531))))
      |> or_fail_with("Expected the password size")
    }),
    it("refuses one byte beyond the server nonce limit", fn() {
      // Arrange
      let nonce = repeat("a", 849)
      // Act
      let actual = challenge_failure("r=" <> nonce <> ",s=c2FsdA==,i=4096")
      // Assert
      actual
      |> should
      |> be_equal(Ok(ConnectFailed(ScramFailed(ServerNonceTooLong(849)))))
      |> or_fail_with("Expected the nonce size")
    }),
  ]
}

fn proof_test(name, profile, length) {
  it(name, fn() {
    // Act
    let actual = verify_login(profile, "pencil", "pencil")
    // Assert
    actual
    |> should
    |> be_equal(Ok(length))
    |> or_fail_with("Expected the exact proof and length")
  })
}

fn password_test(name, challenge, method) {
  it(name, fn() {
    // Act
    let actual = read_missing_password(challenge)
    // Assert
    actual
    |> should
    |> be_equal(Ok(ConnectFailed(PasswordRequired(method))))
    |> or_fail_with("Expected the requested method")
  })
}

fn read_missing_password(challenge) {
  use #(port, _) <- try(start_fake_server(Answer(frame(82, challenge))))
  observe_connection(config(port) |> password(""), "")
}

fn message_tests() {
  [
    refusal_test(
      "ReadyForQuery instead of authentication after a password",
      <<"R", 8:32, 3:32, "Z", 5:32, "I">>,
      UnexpectedLoginMessage(ReadyForQuery),
    ),
    refusal_test(
      "Kerberos V5",
      frame(82, <<2:32>>),
      UnsupportedLoginMethod("Kerberos V5"),
    ),
    refusal_test(
      "GSSAPI",
      frame(82, <<7:32>>),
      UnsupportedLoginMethod("GSSAPI"),
    ),
    refusal_test("SSPI", frame(82, <<9:32>>), UnsupportedLoginMethod("SSPI")),
    refusal_test(
      "unknown SASL",
      frame(82, <<10:32, "OTHER", 0, 0>>),
      UnsupportedLoginMethod("SASL (OTHER)"),
    ),
    refusal_test(
      "PLUS on plaintext",
      frame(82, <<10:32, "SCRAM-SHA-256-PLUS", 0, 0>>),
      ChannelBindingOfferedWithoutTls,
    ),
    refusal_test(
      "protocol 3.1",
      <<"v", 12:32, 3:16, 1:16, 0:32>>,
      UnsupportedProtocolVersion(3, 1),
    ),
    refusal_test(
      "protocol 3.2",
      <<"v", 12:32, 3:16, 2:16, 0:32>>,
      UnsupportedProtocolVersion(3, 2),
    ),
    refusal_test(
      "protocol 4",
      <<"v", 12:32, 4:16, 0:16, 0:32>>,
      UnsupportedProtocolVersion(4, 0),
    ),
    refusal_test(
      "another negotiation",
      <<negotiation:bits, negotiation:bits>>,
      UnexpectedLoginMessage(NegotiateProtocolVersion),
    ),
    refusal_test(
      "premature readiness",
      <<"Z", 5:32, "I">>,
      UnexpectedLoginMessage(ReadyForQuery),
    ),
    refusal_test(
      "success before a challenge",
      <<sasl:bits, auth_ok:bits>>,
      UnexpectedLoginMessage(AuthenticationOk),
    ),
    refusal_test(
      "premature parameter",
      frame(83, <<"name", 0, "value", 0>>),
      UnexpectedLoginMessage(ParameterStatus),
    ),
    refusal_test(
      "duplicate success",
      <<auth_ok:bits, auth_ok:bits>>,
      UnexpectedLoginMessage(AuthenticationOk),
    ),
    it("refuses success in place of the server signature", fn() {
      // Act
      let actual = read_early_success()
      // Assert
      actual
      |> should
      |> be_equal(Ok(ConnectFailed(UnexpectedLoginMessage(AuthenticationOk))))
      |> or_fail_with("Expected the premature AuthenticationOk")
    }),
  ]
}

fn refusal_test(name, bytes, reason) {
  it(name, fn() {
    // Act
    let actual = login_failure(bytes)
    // Assert
    actual
    |> should
    |> be_equal(Ok(ConnectFailed(reason)))
    |> or_fail_with("Expected " <> name)
  })
}
