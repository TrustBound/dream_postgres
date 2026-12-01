//// The money, log_sequence_number, transaction_id, xml, json_path and label
//// path codecs against the exact bytes of PostgreSQL's binary formats.
//// These tests need no server; `codec_probe_test` holds the same types
//// against PostgreSQL 16 to 19.

import dream_postgres/codec
import dream_postgres/internal/codec/value_reading.{Malformed}
import dream_postgres/raw.{Binary}
import dream_test/matchers.{
  be_equal, be_error, be_ok, be_true, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/type_catalog
import matchers/accept_type.{accept_type}
import matchers/decode_as.{decode_as}
import matchers/encode_as.{encode_as}

pub fn tests() -> TestSuite {
  describe("number and path codecs", [
    group("money", [
      it("takes money", fn() {
        // Arrange
        let subject = codec.money

        // Act and assert
        subject
        |> should
        |> accept_type(type_catalog.base("money"))
        |> be_true()
        |> or_fail_with("Expected money to take the type money")
      }),
      it("writes an amount as 64 bits", fn() {
        // Arrange
        let value = 1250

        // Act and assert
        value
        |> should
        |> encode_as(codec.money, type_catalog.base("money"))
        |> be_ok()
        |> be_equal(Binary(<<1250:size(64)>>))
        |> or_fail_with("Expected the eight bytes of 1250")
      }),
      it("writes the least amount", fn() {
        // Arrange
        let value = -9_223_372_036_854_775_808

        // Act and assert
        value
        |> should
        |> encode_as(codec.money, type_catalog.base("money"))
        |> be_ok()
        |> be_equal(Binary(<<0x80, 0, 0, 0, 0, 0, 0, 0>>))
        |> or_fail_with("Expected the eight bytes of the least amount")
      }),
      it("refuses an amount that does not fit 64 bits", fn() {
        // Arrange
        let value = 9_223_372_036_854_775_808

        // Act and assert
        value
        |> should
        |> encode_as(codec.money, type_catalog.base("money"))
        |> be_error()
        |> be_equal("9223372036854775808 is out of range for money")
        |> or_fail_with("Expected an amount past 64 bits to be refused")
      }),
      it("reads an amount below zero", fn() {
        // Arrange
        let cell = Binary(<<-1250:size(64)>>)

        // Act and assert
        cell
        |> should
        |> decode_as(codec.money, type_catalog.base("money"))
        |> be_ok()
        |> be_equal(-1250)
        |> or_fail_with("Expected the amount -1250")
      }),
      it("refuses an amount of four bytes", fn() {
        // Arrange
        let cell = Binary(<<0, 0, 4, 226>>)

        // Act and assert
        cell
        |> should
        |> decode_as(codec.money, type_catalog.base("money"))
        |> be_error()
        |> be_equal(Malformed("4 bytes are not a money value"))
        |> or_fail_with("Expected four bytes to be malformed")
      }),
    ]),
    group("log_sequence_number", [
      it("takes pg_lsn", fn() {
        // Arrange
        let subject = codec.log_sequence_number

        // Act and assert
        subject
        |> should
        |> accept_type(type_catalog.base("pg_lsn"))
        |> be_true()
        |> or_fail_with("Expected log_sequence_number to take the type pg_lsn")
      }),
      it("writes the position 16/B374D848", fn() {
        // Arrange
        let value = 0x16B374D848

        // Act and assert
        value
        |> should
        |> encode_as(codec.log_sequence_number, type_catalog.base("pg_lsn"))
        |> be_ok()
        |> be_equal(Binary(<<0, 0, 0, 0x16, 0xB3, 0x74, 0xD8, 0x48>>))
        |> or_fail_with("Expected the eight bytes of 16/B374D848")
      }),
      it("writes the last position", fn() {
        // Arrange
        let value = 18_446_744_073_709_551_615

        // Act and assert
        value
        |> should
        |> encode_as(codec.log_sequence_number, type_catalog.base("pg_lsn"))
        |> be_ok()
        |> be_equal(Binary(<<255, 255, 255, 255, 255, 255, 255, 255>>))
        |> or_fail_with("Expected eight bytes of ones")
      }),
      it("refuses a position below zero", fn() {
        // Arrange
        let value = -1

        // Act and assert
        value
        |> should
        |> encode_as(codec.log_sequence_number, type_catalog.base("pg_lsn"))
        |> be_error()
        |> be_equal("-1 is out of range for pg_lsn")
        |> or_fail_with("Expected the position -1 to be refused")
      }),
      it("reads the last position with no sign", fn() {
        // Arrange
        let cell = Binary(<<255, 255, 255, 255, 255, 255, 255, 255>>)

        // Act and assert
        cell
        |> should
        |> decode_as(codec.log_sequence_number, type_catalog.base("pg_lsn"))
        |> be_ok()
        |> be_equal(18_446_744_073_709_551_615)
        |> or_fail_with("Expected the position FFFFFFFF/FFFFFFFF")
      }),
      it("refuses a position of two bytes", fn() {
        // Arrange
        let cell = Binary(<<1, 2>>)

        // Act and assert
        cell
        |> should
        |> decode_as(codec.log_sequence_number, type_catalog.base("pg_lsn"))
        |> be_error()
        |> be_equal(Malformed("2 bytes are not a pg_lsn value"))
        |> or_fail_with("Expected two bytes to be malformed")
      }),
    ]),
    group("transaction_id", [
      it("takes xid8", fn() {
        // Arrange
        let subject = codec.transaction_id

        // Act and assert
        subject
        |> should
        |> accept_type(type_catalog.base("xid8"))
        |> be_true()
        |> or_fail_with("Expected transaction_id to take the type xid8")
      }),
      it("writes the identifier 42", fn() {
        // Arrange
        let value = 42

        // Act and assert
        value
        |> should
        |> encode_as(codec.transaction_id, type_catalog.base("xid8"))
        |> be_ok()
        |> be_equal(Binary(<<42:size(64)>>))
        |> or_fail_with("Expected the eight bytes of 42")
      }),
      it("refuses an identifier that does not fit 64 bits", fn() {
        // Arrange
        let value = 18_446_744_073_709_551_616

        // Act and assert
        value
        |> should
        |> encode_as(codec.transaction_id, type_catalog.base("xid8"))
        |> be_error()
        |> be_equal("18446744073709551616 is out of range for xid8")
        |> or_fail_with("Expected an identifier past 64 bits to be refused")
      }),
      it("reads the identifier 42", fn() {
        // Arrange
        let cell = Binary(<<42:size(64)>>)

        // Act and assert
        cell
        |> should
        |> decode_as(codec.transaction_id, type_catalog.base("xid8"))
        |> be_ok()
        |> be_equal(42)
        |> or_fail_with("Expected the identifier 42")
      }),
    ]),
    group("xml", [
      it("takes xml", fn() {
        // Arrange
        let subject = codec.xml

        // Act and assert
        subject
        |> should
        |> accept_type(type_catalog.base("xml"))
        |> be_true()
        |> or_fail_with("Expected xml to take the type xml")
      }),
      it("writes a document as its text", fn() {
        // Arrange
        let value = "<a>b</a>"

        // Act and assert
        value
        |> should
        |> encode_as(codec.xml, type_catalog.base("xml"))
        |> be_ok()
        |> be_equal(Binary(<<"<a>b</a>":utf8>>))
        |> or_fail_with("Expected the bytes of the text")
      }),
      it("reads a document as its text", fn() {
        // Arrange
        let cell = Binary(<<"<a>b</a>":utf8>>)

        // Act and assert
        cell
        |> should
        |> decode_as(codec.xml, type_catalog.base("xml"))
        |> be_ok()
        |> be_equal("<a>b</a>")
        |> or_fail_with("Expected the text of the document")
      }),
    ]),
    group("json_path", [
      it("takes jsonpath", fn() {
        // Arrange
        let subject = codec.json_path

        // Act and assert
        subject
        |> should
        |> accept_type(type_catalog.base("jsonpath"))
        |> be_true()
        |> or_fail_with("Expected json_path to take the type jsonpath")
      }),
      it("writes a path after the version 1", fn() {
        // Arrange
        let value = "$.items[*]"

        // Act and assert
        value
        |> should
        |> encode_as(codec.json_path, type_catalog.base("jsonpath"))
        |> be_ok()
        |> be_equal(Binary(<<1, "$.items[*]":utf8>>))
        |> or_fail_with("Expected the version 1 and the text of the path")
      }),
      it("reads a path after the version 1", fn() {
        // Arrange
        let cell = Binary(<<1, "$.items[*]":utf8>>)

        // Act and assert
        cell
        |> should
        |> decode_as(codec.json_path, type_catalog.base("jsonpath"))
        |> be_ok()
        |> be_equal("$.items[*]")
        |> or_fail_with("Expected the text of the path")
      }),
      it("refuses a path of another version", fn() {
        // Arrange
        let cell = Binary(<<2, "$.items[*]":utf8>>)

        // Act and assert
        cell
        |> should
        |> decode_as(codec.json_path, type_catalog.base("jsonpath"))
        |> be_error()
        |> be_equal(Malformed(
          "the jsonpath value does not start with version 1",
        ))
        |> or_fail_with("Expected the version 2 to be malformed")
      }),
    ]),
    group("label paths", [
      it("takes ltree", fn() {
        // Arrange
        let subject = codec.label_path

        // Act and assert
        subject
        |> should
        |> accept_type(type_catalog.ltree())
        |> be_true()
        |> or_fail_with("Expected label_path to take the type ltree")
      }),
      it("writes a label path after the version 1", fn() {
        // Arrange
        let value = "top.science"

        // Act and assert
        value
        |> should
        |> encode_as(codec.label_path, type_catalog.ltree())
        |> be_ok()
        |> be_equal(Binary(<<1, "top.science":utf8>>))
        |> or_fail_with("Expected the version 1 and the text of the path")
      }),
      it("reads a label path after the version 1", fn() {
        // Arrange
        let cell = Binary(<<1, "top.science":utf8>>)

        // Act and assert
        cell
        |> should
        |> decode_as(codec.label_path, type_catalog.ltree())
        |> be_ok()
        |> be_equal("top.science")
        |> or_fail_with("Expected the text of the path")
      }),
      it("refuses a label path with no version", fn() {
        // Arrange
        let cell = Binary(<<>>)

        // Act and assert
        cell
        |> should
        |> decode_as(codec.label_path, type_catalog.ltree())
        |> be_error()
        |> be_equal(Malformed("the ltree value does not start with version 1"))
        |> or_fail_with("Expected no bytes to be malformed")
      }),
      it("takes lquery", fn() {
        // Arrange
        let subject = codec.label_path_query

        // Act and assert
        subject
        |> should
        |> accept_type(type_catalog.base("lquery"))
        |> be_true()
        |> or_fail_with("Expected label_path_query to take the type lquery")
      }),
      it("reads a pattern of label paths", fn() {
        // Arrange
        let cell = Binary(<<1, "top.*":utf8>>)

        // Act and assert
        cell
        |> should
        |> decode_as(codec.label_path_query, type_catalog.base("lquery"))
        |> be_ok()
        |> be_equal("top.*")
        |> or_fail_with("Expected the text of the pattern")
      }),
      it("takes ltxtquery", fn() {
        // Arrange
        let subject = codec.label_path_text_query

        // Act and assert
        subject
        |> should
        |> accept_type(type_catalog.base("ltxtquery"))
        |> be_true()
        |> or_fail_with(
          "Expected label_path_text_query to take the type ltxtquery",
        )
      }),
      it("reads a full-text pattern of label paths", fn() {
        // Arrange
        let cell = Binary(<<1, "top & sci":utf8>>)

        // Act and assert
        cell
        |> should
        |> decode_as(
          codec.label_path_text_query,
          type_catalog.base("ltxtquery"),
        )
        |> be_ok()
        |> be_equal("top & sci")
        |> or_fail_with("Expected the text of the pattern")
      }),
    ]),
  ])
}
