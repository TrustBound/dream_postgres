//// RFC 4013 section 3 exercised through a full PostgreSQL login.
//// The peer authenticates the normalized string or, for a refused
//// mapping, the unmodified original as PostgreSQL requires.

import dream_postgres/error.{ConnectFailed, PasswordRequired}
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/auth_peer.{Plain, read_missing, verify_login}

/// The tests of SASLprep.
pub fn tests() -> TestSuite {
  describe("dream_postgres/internal/driver/saslprep", [
    group("the examples of RFC 4013 section 3", rfc_tests()),
    group("each rule of the profile", rule_tests()),
  ])
}

fn prepared_test(name: String, input: String, expected: String) {
  it(name, fn() {
    // Act
    let prepared = verify_login(Plain, input, expected)

    // Assert
    prepared
    |> should
    |> be_ok
    |> be_equal(110)
    |> or_fail_with("Expected a full SCRAM exchange for " <> name)
  })
}

fn refused_test(name, input) {
  prepared_test(name, input, input)
}

fn missing_test() {
  it("the empty text is rejected before the client proof", fn() {
    // Act
    let actual = read_missing()

    // Assert
    actual
    |> should
    |> be_equal(Ok(ConnectFailed(PasswordRequired("SCRAM-SHA-256"))))
    |> or_fail_with("Expected an explicit password requirement")
  })
}

fn rfc_tests() {
  [
    prepared_test("1: SOFT HYPHEN mapped to nothing", "I\u{00AD}X", "IX"),
    prepared_test("2: no transformation", "user", "user"),
    prepared_test("3: case preserved", "USER", "USER"),
    prepared_test("4: output is NFKC", "\u{00AA}", "a"),
    prepared_test("5: output is NFKC, matches 1", "\u{2168}", "IX"),
    refused_test("6: prohibited character", "\u{0007}"),
    refused_test("7: bidirectional check", "\u{0627}\u{0031}"),
  ]
}

fn rule_tests() {
  [
    prepared_test("a non-ASCII space becomes SPACE", "a\u{00A0}b", "a b"),
    refused_test("a text that the mapping empties", "\u{00AD}\u{200D}"),
    missing_test(),
    refused_test("a code point that Unicode 3.2 does not assign", "a\u{0221}"),
    refused_test("a private use character", "\u{E000}"),
    prepared_test(
      "a right-to-left text",
      "\u{0627}1\u{0628}",
      "\u{0627}1\u{0628}",
    ),
    refused_test(
      "a right-to-left text with a left-to-right character",
      "\u{0627}a\u{0628}",
    ),
    refused_test(
      "a right-to-left character that does not start the text",
      "1\u{0627}",
    ),
  ]
}
