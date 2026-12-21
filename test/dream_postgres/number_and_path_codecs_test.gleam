//// The money, log_sequence_number, transaction_id, xml, json_path and label
//// path codecs against the exact bytes of PostgreSQL's binary formats.
//// These tests need no server; `codec_probe_test` holds the same types
//// against PostgreSQL 16 to 19.

import dream_postgres/codec.{
  json_path, label_path, label_path_query, label_path_text_query,
  log_sequence_number, money, transaction_id, xml,
}
import dream_postgres/error.{DecodeFailed}
import dream_postgres/raw.{Binary}
import dream_test/matchers.{
  be_equal, be_error, be_ok, be_true, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/type_catalog.{base, ltree}
import matchers/accept_type.{accept_type}
import matchers/decode_as.{decode_as}
import matchers/encode_as.{encode_as}

pub fn tests() -> TestSuite {
  describe("number and path codecs", [
    group("money", [
      it("takes money", fn() {
        // Arrange
        let subject = money

        // Act
        let actual_value =
          subject
          |> should
          |> accept_type(base("money"))

        // Assert
        actual_value
        |> be_true()
        |> or_fail_with("Expected money to take the type money")
      }),
      it("writes an amount as 64 bits", fn() {
        // Arrange
        let value = 1250

        // Act
        let actual_value =
          value
          |> should
          |> encode_as(money, base("money"))

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(<<1250:size(64)>>))
        |> or_fail_with("Expected the eight bytes of 1250")
      }),
      it("writes the least amount", fn() {
        // Arrange
        let value = -9_223_372_036_854_775_808

        // Act
        let actual_value =
          value
          |> should
          |> encode_as(money, base("money"))

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(<<0x80, 0, 0, 0, 0, 0, 0, 0>>))
        |> or_fail_with("Expected the eight bytes of the least amount")
      }),
      it("refuses an amount that does not fit 64 bits", fn() {
        // Arrange
        let value = 9_223_372_036_854_775_808

        // Act
        let actual_value =
          value
          |> should
          |> encode_as(money, base("money"))

        // Assert
        actual_value
        |> be_error()
        |> be_equal("9223372036854775808 is out of range for money")
        |> or_fail_with("Expected an amount past 64 bits to be refused")
      }),
      it("reads an amount below zero", fn() {
        // Arrange
        let cell = Binary(<<-1250:size(64)>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(money, base("money"))

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(-1250)
        |> or_fail_with("Expected the amount -1250")
      }),
      it("refuses an amount of four bytes", fn() {
        // Arrange
        let cell = Binary(<<0, 0, 4, 226>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(money, base("money"))

        // Assert
        actual_value
        |> be_error()
        |> be_equal(DecodeFailed(1, "value", "4 bytes are not a money value"))
        |> or_fail_with("Expected four bytes to be malformed")
      }),
    ]),
    group("log_sequence_number", [
      it("takes pg_lsn", fn() {
        // Arrange
        let subject = log_sequence_number

        // Act
        let actual_value =
          subject
          |> should
          |> accept_type(base("pg_lsn"))

        // Assert
        actual_value
        |> be_true()
        |> or_fail_with("Expected log_sequence_number to take the type pg_lsn")
      }),
      it("writes the position 16/B374D848", fn() {
        // Arrange
        let value = 0x16B374D848

        // Act
        let actual_value =
          value
          |> should
          |> encode_as(log_sequence_number, base("pg_lsn"))

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(<<0, 0, 0, 0x16, 0xB3, 0x74, 0xD8, 0x48>>))
        |> or_fail_with("Expected the eight bytes of 16/B374D848")
      }),
      it("writes the last position", fn() {
        // Arrange
        let value = 18_446_744_073_709_551_615

        // Act
        let actual_value =
          value
          |> should
          |> encode_as(log_sequence_number, base("pg_lsn"))

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(<<255, 255, 255, 255, 255, 255, 255, 255>>))
        |> or_fail_with("Expected eight bytes of ones")
      }),
      it("refuses a position below zero", fn() {
        // Arrange
        let value = -1

        // Act
        let actual_value =
          value
          |> should
          |> encode_as(log_sequence_number, base("pg_lsn"))

        // Assert
        actual_value
        |> be_error()
        |> be_equal("-1 is out of range for pg_lsn")
        |> or_fail_with("Expected the position -1 to be refused")
      }),
      it("reads the last position with no sign", fn() {
        // Arrange
        let cell = Binary(<<255, 255, 255, 255, 255, 255, 255, 255>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(log_sequence_number, base("pg_lsn"))

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(18_446_744_073_709_551_615)
        |> or_fail_with("Expected the position FFFFFFFF/FFFFFFFF")
      }),
      it("refuses a position of two bytes", fn() {
        // Arrange
        let cell = Binary(<<1, 2>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(log_sequence_number, base("pg_lsn"))

        // Assert
        actual_value
        |> be_error()
        |> be_equal(DecodeFailed(1, "value", "2 bytes are not a pg_lsn value"))
        |> or_fail_with("Expected two bytes to be malformed")
      }),
    ]),
    group("transaction_id", [
      it("takes xid8", fn() {
        // Arrange
        let subject = transaction_id

        // Act
        let actual_value =
          subject
          |> should
          |> accept_type(base("xid8"))

        // Assert
        actual_value
        |> be_true()
        |> or_fail_with("Expected transaction_id to take the type xid8")
      }),
      it("writes the identifier 42", fn() {
        // Arrange
        let value = 42

        // Act
        let actual_value =
          value
          |> should
          |> encode_as(transaction_id, base("xid8"))

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(<<42:size(64)>>))
        |> or_fail_with("Expected the eight bytes of 42")
      }),
      it("refuses an identifier that does not fit 64 bits", fn() {
        // Arrange
        let value = 18_446_744_073_709_551_616

        // Act
        let actual_value =
          value
          |> should
          |> encode_as(transaction_id, base("xid8"))

        // Assert
        actual_value
        |> be_error()
        |> be_equal("18446744073709551616 is out of range for xid8")
        |> or_fail_with("Expected an identifier past 64 bits to be refused")
      }),
      it("reads the identifier 42", fn() {
        // Arrange
        let cell = Binary(<<42:size(64)>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(transaction_id, base("xid8"))

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(42)
        |> or_fail_with("Expected the identifier 42")
      }),
    ]),
    group("xml", [
      it("takes xml", fn() {
        // Arrange
        let subject = xml

        // Act
        let actual_value =
          subject
          |> should
          |> accept_type(base("xml"))

        // Assert
        actual_value
        |> be_true()
        |> or_fail_with("Expected xml to take the type xml")
      }),
      it("writes a document as its text", fn() {
        // Arrange
        let value = "<a>b</a>"

        // Act
        let actual_value =
          value
          |> should
          |> encode_as(xml, base("xml"))

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(<<"<a>b</a>":utf8>>))
        |> or_fail_with("Expected the bytes of the text")
      }),
      it("reads a document as its text", fn() {
        // Arrange
        let cell = Binary(<<"<a>b</a>":utf8>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(xml, base("xml"))

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("<a>b</a>")
        |> or_fail_with("Expected the text of the document")
      }),
    ]),
    group("json_path", [
      it("takes jsonpath", fn() {
        // Arrange
        let subject = json_path

        // Act
        let actual_value =
          subject
          |> should
          |> accept_type(base("jsonpath"))

        // Assert
        actual_value
        |> be_true()
        |> or_fail_with("Expected json_path to take the type jsonpath")
      }),
      it("writes a path after the version 1", fn() {
        // Arrange
        let value = "$.items[*]"

        // Act
        let actual_value =
          value
          |> should
          |> encode_as(json_path, base("jsonpath"))

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(<<1, "$.items[*]":utf8>>))
        |> or_fail_with("Expected the version 1 and the text of the path")
      }),
      it("reads a path after the version 1", fn() {
        // Arrange
        let cell = Binary(<<1, "$.items[*]":utf8>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(json_path, base("jsonpath"))

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("$.items[*]")
        |> or_fail_with("Expected the text of the path")
      }),
      it("refuses a path of another version", fn() {
        // Arrange
        let cell = Binary(<<2, "$.items[*]":utf8>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(json_path, base("jsonpath"))

        // Assert
        actual_value
        |> be_error()
        |> be_equal(DecodeFailed(
          1,
          "value",
          "the jsonpath value does not start with version 1",
        ))
        |> or_fail_with("Expected the version 2 to be malformed")
      }),
    ]),
    group("label paths", [
      it("takes ltree", fn() {
        // Arrange
        let subject = label_path

        // Act
        let actual_value =
          subject
          |> should
          |> accept_type(ltree())

        // Assert
        actual_value
        |> be_true()
        |> or_fail_with("Expected label_path to take the type ltree")
      }),
      it("writes a label path after the version 1", fn() {
        // Arrange
        let value = "top.science"

        // Act
        let actual_value =
          value
          |> should
          |> encode_as(label_path, ltree())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(<<1, "top.science":utf8>>))
        |> or_fail_with("Expected the version 1 and the text of the path")
      }),
      it("reads a label path after the version 1", fn() {
        // Arrange
        let cell = Binary(<<1, "top.science":utf8>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(label_path, ltree())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("top.science")
        |> or_fail_with("Expected the text of the path")
      }),
      it("refuses a label path with no version", fn() {
        // Arrange
        let cell = Binary(<<>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(label_path, ltree())

        // Assert
        actual_value
        |> be_error()
        |> be_equal(DecodeFailed(
          1,
          "value",
          "the ltree value does not start with version 1",
        ))
        |> or_fail_with("Expected no bytes to be malformed")
      }),
      it("takes lquery", fn() {
        // Arrange
        let subject = label_path_query

        // Act
        let actual_value =
          subject
          |> should
          |> accept_type(base("lquery"))

        // Assert
        actual_value
        |> be_true()
        |> or_fail_with("Expected label_path_query to take the type lquery")
      }),
      it("reads a pattern of label paths", fn() {
        // Arrange
        let cell = Binary(<<1, "top.*":utf8>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(label_path_query, base("lquery"))

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("top.*")
        |> or_fail_with("Expected the text of the pattern")
      }),
      it("takes ltxtquery", fn() {
        // Arrange
        let subject = label_path_text_query

        // Act
        let actual_value =
          subject
          |> should
          |> accept_type(base("ltxtquery"))

        // Assert
        actual_value
        |> be_true()
        |> or_fail_with(
          "Expected label_path_text_query to take the type ltxtquery",
        )
      }),
      it("reads a full-text pattern of label paths", fn() {
        // Arrange
        let cell = Binary(<<1, "top & sci":utf8>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(label_path_text_query, base("ltxtquery"))

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("top & sci")
        |> or_fail_with("Expected the text of the pattern")
      }),
    ]),
  ])
}
