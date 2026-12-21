//// Tests for `dream_postgres/internal/driver/replacement_text`: each kind
//// of byte sequence that is not UTF-8 becomes U+FFFD as the Unicode
//// Standard recommends ("U+FFFD Substitution of Maximal Subparts"). The
//// expected texts are the ones Python's `bytes.decode("utf-8", "replace")`
//// gives for the same bytes.

import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/text_peer.{read_message}

/// The tests of the text with replacements.
pub fn tests() -> TestSuite {
  describe("dream_postgres/internal/driver/replacement_text", [
    it("keeps text that is UTF-8", fn() {
      // Act
      let actual_value =
        <<"café":utf8>>
        |> read_message
        |> should
        |> be_ok

      // Assert
      actual_value
      |> be_equal("café")
      |> or_fail_with("Expected café")
    }),
    it(
      "gives one U+FFFD for a character cut after two of its three bytes",
      fn() {
        // Act
        let actual_value =
          <<"a":utf8, 0xE6, 0x9C>>
          |> read_message
          |> should
          |> be_ok

        // Assert
        actual_value
        |> be_equal("a\u{FFFD}")
        |> or_fail_with("Expected one replacement for the cut character")
      },
    ),
    it("gives a U+FFFD for a continuation byte with no lead", fn() {
      // Act
      let actual_value =
        <<0xAC, "b":utf8>>
        |> read_message
        |> should
        |> be_ok

      // Assert
      actual_value
      |> be_equal("\u{FFFD}b")
      |> or_fail_with("Expected a replacement for the lone byte")
    }),
    it("gives a U+FFFD for each byte when the lead starts no character", fn() {
      // Act
      let actual_value =
        <<0xC0, 0x80>>
        |> read_message
        |> should
        |> be_ok

      // Assert
      actual_value
      |> be_equal("\u{FFFD}\u{FFFD}")
      |> or_fail_with("Expected two replacements")
    }),
    it("gives a U+FFFD for a two-byte lead with no continuation", fn() {
      // Act
      let actual_value =
        <<0xC3, "x":utf8>>
        |> read_message
        |> should
        |> be_ok

      // Assert
      actual_value
      |> be_equal("\u{FFFD}x")
      |> or_fail_with("Expected a replacement before x")
    }),
    it("gives a U+FFFD for E0 before a byte below A0", fn() {
      // Act
      let actual_value =
        <<0xE0, 0x80, "x":utf8>>
        |> read_message
        |> should
        |> be_ok

      // Assert
      actual_value
      |> be_equal("\u{FFFD}\u{FFFD}x")
      |> or_fail_with("Expected two replacements before x")
    }),
    it("gives a U+FFFD for each byte of an encoded surrogate", fn() {
      // Act
      let actual_value =
        <<0xED, 0xA0, 0x80>>
        |> read_message
        |> should
        |> be_ok

      // Assert
      actual_value
      |> be_equal("\u{FFFD}\u{FFFD}\u{FFFD}")
      |> or_fail_with("Expected three replacements")
    }),
    it("gives one U+FFFD for a four-byte character cut after three bytes", fn() {
      // Act
      let actual_value =
        <<0xF0, 0x90, 0x80, "x":utf8>>
        |> read_message
        |> should
        |> be_ok

      // Assert
      actual_value
      |> be_equal("\u{FFFD}x")
      |> or_fail_with("Expected one replacement before x")
    }),
    it("gives a U+FFFD for each byte above U+10FFFF", fn() {
      // Act
      let actual_value =
        <<0xF4, 0x90, 0x80, 0x80>>
        |> read_message
        |> should
        |> be_ok

      // Assert
      actual_value
      |> be_equal("\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}")
      |> or_fail_with("Expected four replacements")
    }),
    it("gives one U+FFFD for an F1 lead cut after two bytes", fn() {
      // Act
      let actual_value =
        <<0xF1, 0x80, "x":utf8>>
        |> read_message
        |> should
        |> be_ok

      // Assert
      actual_value
      |> be_equal("\u{FFFD}x")
      |> or_fail_with("Expected one replacement before x")
    }),
  ])
}
