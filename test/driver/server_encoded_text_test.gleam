//// Tests for the server-encoded session text of
//// `dream_postgres/internal/driver/session_text`, and for the report of
//// such a session made into texts.

import dream_postgres/internal/driver/message.{
  ServerReport, get_report_with_string_texts,
}
import dream_postgres/internal/driver/replacement_text.{
  get_text_with_replacements,
}
import dream_postgres/internal/driver/session_text.{
  get_client_encoding, get_span_sql, read, read_report, server_encoded_text,
  write,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import gleam/option.{None, Some}

/// The tests of the server-encoded session text.
pub fn tests() -> TestSuite {
  describe("server-encoded session text", [
    group("the session", [
      it("starts with the client_encoding SQL_ASCII", fn() {
        // Act
        let encoding = get_client_encoding(server_encoded_text())

        // Assert
        encoding
        |> should
        |> be_equal("SQL_ASCII")
        |> or_fail_with("Expected SQL_ASCII, so the server converts nothing")
      }),
      it("reads the bytes of a text as they are", fn() {
        // Act
        let text = read(server_encoded_text(), <<0xC6, 0xFC>>)

        // Assert
        text
        |> should
        |> be_equal(Ok(<<0xC6, 0xFC>>))
        |> or_fail_with("Expected the EUC_JP bytes of 日 as they are")
      }),
      it("writes a text as its bytes", fn() {
        // Act
        let bytes = write(server_encoded_text(), <<0xC6, 0xFC>>)

        // Assert
        bytes
        |> should
        |> be_equal(<<0xC6, 0xFC>>)
        |> or_fail_with("Expected the bytes of the text")
      }),
      it("reads a report field with a cut character as it is", fn() {
        // Act
        let text = read_report(server_encoded_text(), <<"x":utf8, 0xC6>>)

        // Assert
        text
        |> should
        |> be_equal(<<"x":utf8, 0xC6>>)
        |> or_fail_with("Expected the cut bytes, with no replacement")
      }),
      it("records SQL that is UTF-8 in a span", fn() {
        // Act
        let recorded = get_span_sql(server_encoded_text(), <<"SELECT 1":utf8>>)

        // Assert
        recorded
        |> should
        |> be_equal(Some("SELECT 1"))
        |> or_fail_with("Expected the SQL in the span")
      }),
      it("records no SQL that is not UTF-8 in a span", fn() {
        // Act
        let recorded =
          get_span_sql(server_encoded_text(), <<"SELECT ":utf8, 0xC6>>)

        // Assert
        recorded
        |> should
        |> be_equal(None)
        |> or_fail_with("Expected no SQL in the span")
      }),
    ]),
    group("a report of the session as texts", [
      it("reads every text of the report, an unnamed field too", fn() {
        // Arrange
        let report =
          ServerReport(
            severity: "ERROR",
            localized_severity: <<"ERROR":utf8>>,
            code: "42601",
            message: <<"syntax error at or near \"x":utf8, 0xC6, "\"":utf8>>,
            detail: Some(<<"detail":utf8>>),
            hint: None,
            position: Some(8),
            internal_position: None,
            internal_query: None,
            context: None,
            schema: None,
            table: None,
            column: None,
            data_type: None,
            constraint: None,
            file: Some(<<"scan.l":utf8>>),
            line: Some(1244),
            routine: Some(<<"scanner_yyerror":utf8>>),
            other_fields: [#(90, <<"new":utf8>>)],
          )

        // Act
        let texts =
          get_report_with_string_texts(report, get_text_with_replacements)

        // Assert
        texts
        |> should
        |> be_equal(
          ServerReport(
            severity: "ERROR",
            localized_severity: "ERROR",
            code: "42601",
            message: "syntax error at or near \"x\u{FFFD}\"",
            detail: Some("detail"),
            hint: None,
            position: Some(8),
            internal_position: None,
            internal_query: None,
            context: None,
            schema: None,
            table: None,
            column: None,
            data_type: None,
            constraint: None,
            file: Some("scan.l"),
            line: Some(1244),
            routine: Some("scanner_yyerror"),
            other_fields: [#(90, "new")],
          ),
        )
        |> or_fail_with("Expected each text read, with U+FFFD for the cut")
      }),
    ]),
  ])
}
