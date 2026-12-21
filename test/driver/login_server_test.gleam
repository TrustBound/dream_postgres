//// Check the authentication and transport selected by each local
//// PostgreSQL server. The public client chooses fresh 18-byte nonces
//// and prefers channel binding whenever the server offers it over TLS.

import dream_postgres/error.{InvalidConfig, ZeroByteInPassword}
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import driver/servers.{type Server, driver_servers}
import fixtures/login_probe.{
  authenticate, check_mechanism, read_invalid_password, read_login_code,
  read_minor_version, read_url_login,
}
import gleam/int.{to_string}
import gleam/list.{map}

/// Authentication on the real servers and selection on a local peer.
pub fn tests() -> TestSuite {
  describe("logging in to real servers", map(driver_servers(), server_tests))
}

fn server_tests(server: Server) {
  let port = server.port
  group("PostgreSQL " <> to_string(server.version), [
    it("uses the password from the decoded URL", fn() {
      // Act
      let answer = read_url_login(port)

      // Assert
      answer
      |> should
      |> be_equal(Ok(#("dream", False)))
      |> or_fail_with("Expected a session for the URL user")
    }),
    it("rejects a zero byte in a decoded password", fn() {
      // Act
      let reason = read_invalid_password(port)

      // Assert
      reason
      |> should
      |> be_equal(Ok(InvalidConfig(ZeroByteInPassword)))
      |> or_fail_with("Expected rejection before starting a login")
    }),
    check_login("logs in with trust", port, "dream_trust", "", False),
    check_login(
      "logs in with a cleartext password",
      port,
      "dream_cleartext",
      "dream",
      False,
    ),
    check_login("logs in with MD5", port, "dream_md5", "dream", False),
    check_login("logs in with SCRAM-SHA-256", port, "dream", "dream", False),
    check_login(
      "authenticates through verified TLS",
      port,
      "dream",
      "dream",
      True,
    ),
    check_login(
      "authenticates a TLS-only user",
      port,
      "dream_tls",
      "dream",
      True,
    ),
    check_nonce(
      "uses fresh nonces for SCRAM-SHA-256",
      port,
      False,
      False,
      "SCRAM-SHA-256",
    ),
    check_nonce(
      "uses fresh nonces and prefers channel binding over TLS",
      port,
      True,
      True,
      "SCRAM-SHA-256-PLUS",
    ),
    check_nonce(
      "uses plain SCRAM over TLS when PLUS is absent",
      port,
      True,
      False,
      "SCRAM-SHA-256",
    ),
    check_failure(
      "gives 28P01 for a wrong SCRAM password",
      port,
      "dream",
      "wrong",
      "28P01",
    ),
    check_failure(
      "gives 28P01 for a wrong MD5 password",
      port,
      "dream_md5",
      "wrong",
      "28P01",
    ),
    check_failure(
      "gives 28000 for dream_tls without TLS",
      port,
      "dream_tls",
      "dream",
      "28000",
    ),
    protocol_test(server),
  ])
}

fn check_login(name, port, account, secret, encrypted) {
  it(name, fn() {
    // Act
    let result = authenticate(port, account, secret, encrypted)
    // Assert
    result
    |> should
    |> be_ok
    |> be_equal(#(account, encrypted))
    |> or_fail_with(
      "Expected an idle authenticated session with the selected transport",
    )
  })
}

fn check_failure(name, port, account, secret, expected) {
  it(name, fn() {
    // Act
    let result = read_login_code(port, account, secret)
    // Assert
    result
    |> should
    |> be_ok
    |> be_equal(expected)
    |> or_fail_with("Expected the rejection SQLSTATE")
  })
}

fn check_nonce(name, port, encrypted, plus, expected) {
  it(name, fn() {
    // Act
    let result = check_mechanism(port, encrypted, plus)
    // Assert
    result
    |> should
    |> be_ok
    |> be_equal(#(expected, 18))
    |> or_fail_with(
      "Expected two distinct 18-byte nonces with the selected mechanism",
    )
  })
}

fn protocol_test(server: Server) {
  it("the server negotiates its newest supported minor up to 3.2", fn() {
    // Arrange
    let expected = case server.version >= 18 {
      True -> 2
      False -> 0
    }
    // Act
    let result = read_minor_version(server.port)
    // Assert
    result
    |> should
    |> be_ok
    |> be_equal(expected)
    |> or_fail_with("Expected the protocol version supported by the server")
  })
}
