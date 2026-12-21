//// Public server-encoded statements, notices, spans and error reports.

import dream_postgres/error.{ErrorSeverity, ServerError}
import dream_postgres/sql_state.{SyntaxError}
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/text_peer.{
  read_column, read_notice_bytes, read_refusal, read_span, send_bytes,
}
import gleam/option.{None, Some}
import matchers/extract_span_attribute.{extract_span_attribute}

/// Check fields that must stay bytes and fields rendered for users.
pub fn tests() -> TestSuite {
  describe("server-encoded session text", [
    group("the session", [
      it("starts with the client_encoding SQL_ASCII", fn() {
        // Act
        let actual = send_bytes(<<"SELECT 1">>)

        // Assert
        actual
        |> should
        |> be_ok
        |> be_equal([])
        |> or_fail_with("The peer requires SQL_ASCII")
      }),
      it("reads the bytes of a text as they are", fn() {
        // Act
        let actual = read_column()

        // Assert
        actual
        |> should
        |> be_ok
        |> be_equal(<<0xC6, 0xFC>>)
        |> or_fail_with("Expected the EUC_JP bytes of the column")
      }),
      it("writes a text as its bytes", fn() {
        // Act
        let actual = send_bytes(<<0xC6, 0xFC>>)

        // Assert
        actual
        |> should
        |> be_ok
        |> be_equal([])
        |> or_fail_with("The peer requires those exact SQL bytes")
      }),
      it("reads a report field with a cut character as it is", fn() {
        // Act
        let actual = read_notice_bytes()

        // Assert
        actual
        |> should
        |> be_ok
        |> be_equal(<<"x", 0xC6>>)
        |> or_fail_with("Expected the original bytes")
      }),
      it("records SQL that is UTF-8 in a span", fn() {
        // Act
        let actual = read_span(<<"SELECT 1">>)

        // Assert
        actual
        |> should
        |> be_ok
        |> extract_span_attribute(key: "db.query.text")
        |> be_equal(Some("SELECT 1"))
        |> or_fail_with("Expected SQL in the span")
      }),
      it("records no SQL that is not UTF-8 in a span", fn() {
        // Act
        let actual = read_span(<<"SELECT ", 0xC6>>)

        // Assert
        actual
        |> should
        |> be_ok
        |> extract_span_attribute(key: "db.query.text")
        |> be_equal(None)
        |> or_fail_with("Expected no SQL in the span")
      }),
    ]),
    group("a report of the session as texts", [
      it("reads every text of the report, an unnamed field too", fn() {
        // Act
        let texts =
          read_refusal(<<"syntax error at or near \"x":utf8, 0xC6, "\"">>)

        // Assert
        texts
        |> should
        |> be_ok
        |> be_equal(
          ServerError(
            severity: ErrorSeverity,
            localized_severity: "ERROR",
            sql_state: SyntaxError,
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
