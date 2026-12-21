//// Check a complete public login with a fresh client nonce. The
//// loopback peer checks its own calculations against the RFC 7677
//// transcript before verifying the application response. The PostgreSQL
//// user is sent in StartupMessage and the SCRAM user field is empty.

import dream_postgres/error.{
  type ScramFault, ConnectFailed, InvalidIterationCount, InvalidSalt,
  InvalidServerFinalMessage, InvalidServerFirstMessage, MandatoryExtension,
  ScramFailed, ServerNonceMismatch, ServerNonceTooLong, ServerReportedError,
  ServerSignatureMismatch,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/auth_peer.{
  Bound, ExtendFinal, ExtendFirst, LongNonce, LongPlain, Plain, Unbound,
  check_echo, verify_login,
}
import fixtures/protocol_peer.{final_failure, frame, login_failure}
import gleam/list.{map}
import gleam/string.{repeat}

type ServerMessageCase {
  ServerMessageCase(name: String, message: BitArray, error: ScramFault)
}

/// SCRAM over plaintext and TLS, including failures in both server messages.
pub fn tests() -> TestSuite {
  describe("dream_postgres/internal/driver/scram", [
    group("the example of RFC 7677", [
      login_test(
        "verifies the client proof and server signature with fresh nonces",
        Plain,
        "pencil",
        "pencil",
        110,
      ),
      login_test(
        "applies SASLprep before computing the proof",
        Plain,
        "pen\u{00AD}cil",
        "pencil",
        110,
      ),
    ]),
    group("the client messages", [
      login_test(
        "keeps commas and equals in the startup user only",
        Plain,
        "a=b,c",
        "a=b,c",
        110,
      ),
      login_test(
        "uses the y flag when TLS offers no PLUS",
        Unbound,
        "pencil",
        "pencil",
        110,
      ),
      login_test(
        "includes the peer certificate hash with PLUS",
        Bound,
        "pencil",
        "pencil",
        182,
      ),
      login_test(
        "preserves the bytes of a refused password",
        Plain,
        "pen\u{0007}cil",
        "pen\u{0007}cil",
        110,
      ),
      login_test(
        "normalizes a password while using TLS",
        Unbound,
        "pen\u{00AD}cil",
        "pencil",
        110,
      ),
      login_test(
        "normalizes a password while bound to a certificate",
        Bound,
        "pen\u{00AD}cil",
        "pencil",
        182,
      ),
      login_test(
        "keeps raw password bytes with a bound channel",
        Bound,
        "pen\u{0007}cil",
        "pen\u{0007}cil",
        182,
      ),
    ]),
    group("optional extensions", [
      login_test(
        "uses an extended challenge in the client proof",
        ExtendFirst,
        "pencil",
        "pencil",
        110,
      ),
      login_test(
        "verifies a signature with a following extension",
        ExtendFinal,
        "pencil",
        "pencil",
        110,
      ),
    ]),
    login_test(
      "sends a 1020 byte response for an 848 byte nonce and SHA-512 certificate",
      LongNonce,
      "pencil",
      "pencil",
      1020,
    ),
    login_test(
      "accepts an 848 byte nonce without TLS",
      LongPlain,
      "pencil",
      "pencil",
      904,
    ),
    it("rejects a server nonce identical to the client's nonce", fn() {
      // Act
      let actual = check_echo()
      // Assert
      actual
      |> should
      |> be_equal(Ok(True))
      |> or_fail_with("Expected the original nonce in the refusal")
    }),
    group(
      "server-first-messages that are wrong",
      map(server_first_cases(), server_first_test),
    ),
    group(
      "server-final-messages that are wrong",
      map(server_final_cases(), server_final_test),
    ),
  ])
}

fn login_test(name, profile, input, expected, size) {
  it(name, fn() {
    // Act
    let actual = verify_login(profile, input, expected)
    // Assert
    actual
    |> should
    |> be_equal(Ok(size))
    |> or_fail_with("Expected the verified SCRAM exchange and final length")
  })
}

fn server_first_test(test_case: ServerMessageCase) {
  it(test_case.name, fn() {
    // Arrange
    let first = frame(82, <<11:32, test_case.message:bits>>)
    // Act
    let actual =
      login_failure(<<"R", 23:32, 10:32, "SCRAM-SHA-256", 0, 0, first:bits>>)
    // Assert
    actual
    |> should
    |> be_equal(Ok(ConnectFailed(ScramFailed(test_case.error))))
    |> or_fail_with("Expected a typed challenge failure for " <> test_case.name)
  })
}

fn server_final_test(test_case: ServerMessageCase) {
  it(test_case.name, fn() {
    // Act
    let actual = final_failure(test_case.message)
    // Assert
    actual
    |> should
    |> be_equal(Ok(ConnectFailed(ScramFailed(test_case.error))))
    |> or_fail_with("Expected a typed signature failure for " <> test_case.name)
  })
}

fn server_first_cases() -> List(ServerMessageCase) {
  [
    ServerMessageCase(
      "a server nonce of 849 bytes, one more than longest_server_nonce",
      <<
        "r=rOprNGfwEbeRWgbNEkqO":utf8,
        repeat("a", 829):utf8,
        ",s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096",
      >>,
      ServerNonceTooLong(849),
    ),
    ServerMessageCase(
      "bytes that are not UTF-8",
      <<255>>,
      InvalidServerFirstMessage(<<255>>),
    ),
    ServerMessageCase(
      "a message that starts with the mandatory extension m=",
      <<"m=future,r=rOprNGfwEbeRWgbNEkqOabc,s=AAAA,i=4096">>,
      MandatoryExtension("m=future,r=rOprNGfwEbeRWgbNEkqOabc,s=AAAA,i=4096"),
    ),
    ServerMessageCase(
      "a message without the iteration count",
      <<"r=rOprNGfwEbeRWgbNEkqOabc,s=AAAA">>,
      InvalidServerFirstMessage(<<"r=rOprNGfwEbeRWgbNEkqOabc,s=AAAA">>),
    ),
    ServerMessageCase(
      "a nonce that does not start with the client's nonce",
      <<"r=other,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096">>,
      ServerNonceMismatch("other"),
    ),
    ServerMessageCase(
      "a salt that is not base64",
      <<"r=rOprNGfwEbeRWgbNEkqOabc,s=***,i=4096">>,
      InvalidSalt("***"),
    ),
    ServerMessageCase(
      "an iteration count of 0",
      <<"r=rOprNGfwEbeRWgbNEkqOabc,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=0">>,
      InvalidIterationCount("0"),
    ),
    ServerMessageCase(
      "an iteration count that is not a number",
      <<"r=rOprNGfwEbeRWgbNEkqOabc,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=many">>,
      InvalidIterationCount("many"),
    ),
  ]
}

fn server_final_cases() -> List(ServerMessageCase) {
  [
    ServerMessageCase(
      "an error of the server",
      <<"e=invalid-proof">>,
      ServerReportedError("invalid-proof"),
    ),
    ServerMessageCase(
      "a wrong signature",
      <<"v=XWerSOwJj3Jipqf9+ifSFHLsATHu/Paues7tk7jd0vc=">>,
      ServerSignatureMismatch,
    ),
    ServerMessageCase(
      "a signature that is too short",
      <<"v=AQID">>,
      ServerSignatureMismatch,
    ),
    ServerMessageCase(
      "a signature that is not base64",
      <<"v=***">>,
      InvalidServerFinalMessage(<<"v=***">>),
    ),
    ServerMessageCase(
      "a message with another attribute",
      <<"x=1">>,
      InvalidServerFinalMessage(<<"x=1">>),
    ),
  ]
}
