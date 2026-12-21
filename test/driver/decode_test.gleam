//// Read actual PostgreSQL frames through the client. A public listener
//// attempts startup for each proper prefix and must wait until disconnection.

import dream_postgres/config.{type ServerNotice, ServerNotice}
import dream_postgres/error.{
  type MessageFault, AuthenticationCleartextPassword, AuthenticationGss,
  AuthenticationGssContinue, AuthenticationKerberosV5, AuthenticationMd5Password,
  AuthenticationOk, AuthenticationSasl, AuthenticationSaslContinue,
  AuthenticationSaslFinal, AuthenticationSspi, BindComplete,
  BytesBeforeTlsHandshake, ClientEncodingChanged, CloseComplete, ConnectFailed,
  ConnectTimedOut, CopyBothResponse, CopyData, CopyDone, CopyInResponse,
  CopyOutResponse, EmptyQueryResponse, ErrorSeverity, FunctionCallResponse,
  InvalidMessageBody, InvalidMessageLength, InvalidReportNumber,
  InvalidSecretKeyLength, InvalidUtf8, MissingReportField,
  NegotiateProtocolVersion, NoData, NoticeSeverity, ParseComplete,
  PortalSuspended, ReadyForQuery, ServerError, ServerHasNoTls, TlsAlert,
  TlsFailed, TlsRequestAnsweredWithError, UndecodableServerMessage,
  UnexpectedTlsAnswer, UnknownAuthenticationRequest, UnknownFormatCode,
  UnknownMessageType, UnknownTransactionStatus, WarningSeverity,
}
import dream_postgres/sql_state.{SuccessfulCompletion, UniqueViolation, Warning}
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import driver/fake_server.{NotTls, SslReply, start_fake_server}
import fixtures/decoder_sessions.{
  check_columns, check_key, check_kind, check_notice, check_notification,
  check_parameter, check_parameters, check_parse, check_remainder, check_report,
  check_row, check_tag,
}
import fixtures/protocol_peer.{prepare_failure, tls_failure, tls_refusal}
import fixtures/recorded_peer.{check_message_cuts}
import gleam/bit_array.{byte_size, concat}
import gleam/list.{flatten, map}
import gleam/option.{None, Some}
import matchers/be_equal_parts.{be_equal_parts}

type MessageCase {
  MessageCase(
    name: String,
    bytes: BitArray,
    check: fn(BitArray) -> Result(Nil, String),
  )
}

type ErrorCase {
  ErrorCase(name: String, bytes: BitArray, error: MessageFault)
}

/// The tests of the decoder.
pub fn tests() -> TestSuite {
  describe("the public backend decoder", [
    group(
      "each backend message from its bytes",
      map(message_cases(), message_test),
    ),
    group(
      "each backend message cut at any byte",
      map(message_cases(), every_cut_test),
    ),
    group("the bytes after a message", [rest_test()]),
    group("bytes that are not a message", map(error_cases(), error_test)),
    group("the answer to an encryption request", answer_tests()),
    group("texts that do not read as the session's", [
      it("a notice with a cut character has U+FFFD in its place", fn() {
        // Arrange
        let bytes = <<
          "N", 32:32, "SNOTICE":utf8, 0, "VNOTICE":utf8, 0, "C00000":utf8, 0,
          "M", 0xE6, 0x9C, 0, 0,
        >>

        // Act
        let result =
          check_notice(minimal_report("NOTICE", "\u{FFFD}", []), bytes)
        // Assert
        result
        |> should
        |> be_equal(Ok(Nil))
        |> or_fail_with("Expected U+FFFD for the cut character")
      }),
      it("a client_encoding of LATIN1 ends the session", fn() {
        // Arrange
        let bytes = <<"S", 27:32, "client_encoding", 0, "LATIN1", 0>>
        // Act
        let actual = prepare_failure(bytes)
        // Assert
        actual
        |> should
        |> be_equal(
          Ok(UndecodableServerMessage(ClientEncodingChanged("LATIN1"))),
        )
        |> or_fail_with("Expected the rejected encoding")
      }),
    ]),
  ])
}

fn message_test(test_case: MessageCase) {
  it(test_case.name, fn() {
    // Act
    let observed = test_case.check(test_case.bytes)
    // Assert
    observed
    |> should
    |> be_equal(Ok(Nil))
    |> or_fail_with("Expected the public response to " <> test_case.name)
  })
}

fn every_cut_test(test_case: MessageCase) {
  it(test_case.name, fn() {
    // Act
    let result = check_message_cuts(test_case.bytes)
    // Assert
    result
    |> should
    |> be_equal(Ok(byte_size(test_case.bytes)))
    |> or_fail_with(
      "Expected a closed socket after every proper prefix of " <> test_case.name,
    )
  })
}

fn rest_test() {
  it("reads a complete second message before the trailing partial frame", fn() {
    // Arrange
    let bytes = <<"1", 4:32, "2", 4:32, "Z">>
    // Act
    let result = check_remainder(BindComplete, bytes)
    // Assert
    result
    |> should
    |> be_equal(Ok(Nil))
    |> or_fail_with(
      "Expected the unexpected BindComplete after the ParseComplete",
    )
  })
}

fn error_test(test_case: ErrorCase) {
  it(test_case.name, fn() {
    // Act
    let actual = prepare_failure(test_case.bytes)
    // Assert
    actual
    |> should
    |> be_equal(Ok(UndecodableServerMessage(test_case.error)))
    |> or_fail_with("Expected a precise message fault for " <> test_case.name)
  })
}

fn message_cases() -> List(MessageCase) {
  flatten([
    authentication_cases(),
    startup_cases(),
    query_cases(),
    copy_cases(),
    report_cases(),
  ])
}

fn authentication_cases() -> List(MessageCase) {
  [
    MessageCase("AuthenticationOk", <<"R", 8:32, 0:32>>, check_kind(
      AuthenticationOk,
      _,
    )),
    MessageCase("AuthenticationKerberosV5", <<"R", 8:32, 2:32>>, check_kind(
      AuthenticationKerberosV5,
      _,
    )),
    MessageCase(
      "AuthenticationCleartextPassword",
      <<"R", 8:32, 3:32>>,
      check_kind(AuthenticationCleartextPassword, _),
    ),
    MessageCase(
      "AuthenticationMD5Password",
      <<"R", 12:32, 5:32, 1, 2, 3, 4>>,
      check_kind(AuthenticationMd5Password, _),
    ),
    MessageCase("AuthenticationGSS", <<"R", 8:32, 7:32>>, check_kind(
      AuthenticationGss,
      _,
    )),
    MessageCase(
      "AuthenticationGSSContinue",
      <<"R", 11:32, 8:32, 9, 8, 7>>,
      check_kind(AuthenticationGssContinue, _),
    ),
    MessageCase("AuthenticationSSPI", <<"R", 8:32, 9:32>>, check_kind(
      AuthenticationSspi,
      _,
    )),
    MessageCase(
      "AuthenticationSASL with two mechanisms",
      <<
        "R", 42:32, 10:32, "SCRAM-SHA-256-PLUS":utf8, 0, "SCRAM-SHA-256":utf8, 0,
        0,
      >>,
      check_kind(AuthenticationSasl, _),
    ),
    MessageCase(
      "AuthenticationSASLContinue",
      <<"R", 14:32, 11:32, "r=abc,":utf8>>,
      check_kind(AuthenticationSaslContinue, _),
    ),
    MessageCase(
      "AuthenticationSASLFinal",
      <<"R", 12:32, 12:32, "v=xy":utf8>>,
      check_kind(AuthenticationSaslFinal, _),
    ),
  ]
}

fn startup_cases() -> List(MessageCase) {
  [
    MessageCase(
      "BackendKeyData with a 4-byte key",
      <<"K", 12:32, 4321:32, 1, 2, 3, 4>>,
      check_key(<<4321:32, 1, 2, 3, 4>>, _),
    ),
    MessageCase(
      "BackendKeyData with a 32-byte key of protocol 3.2",
      <<"K", 40:32, 4321:32, 5:256>>,
      check_key(<<4321:32, 5:256>>, _),
    ),
    MessageCase(
      "NegotiateProtocolVersion",
      <<"v", 25:32, 3:16, 0:16, 1:32, "_pq_.unknown":utf8, 0>>,
      check_kind(NegotiateProtocolVersion, _),
    ),
    MessageCase(
      "ParameterStatus",
      <<"S", 25:32, "client_encoding":utf8, 0, "UTF8":utf8, 0>>,
      check_parameter,
    ),
    MessageCase("ReadyForQuery idle", <<"Z", 5:32, "I">>, check_kind(
      ReadyForQuery,
      _,
    )),
    MessageCase(
      "ReadyForQuery in a transaction",
      <<"Z", 5:32, "T">>,
      check_kind(ReadyForQuery, _),
    ),
    MessageCase(
      "ReadyForQuery in a failed transaction",
      <<"Z", 5:32, "E">>,
      check_kind(ReadyForQuery, _),
    ),
    MessageCase(
      "NotificationResponse",
      <<"A", 18:32, 4321:32, "jobs":utf8, 0, "done":utf8, 0>>,
      check_notification,
    ),
  ]
}

fn query_cases() -> List(MessageCase) {
  [
    MessageCase("ParseComplete", <<"1", 4:32>>, check_parse(ParseComplete, _)),
    MessageCase("BindComplete", <<"2", 4:32>>, check_kind(BindComplete, _)),
    MessageCase("CloseComplete", <<"3", 4:32>>, check_kind(CloseComplete, _)),
    MessageCase("NoData", <<"n", 4:32>>, check_kind(NoData, _)),
    MessageCase("PortalSuspended", <<"s", 4:32>>, check_kind(PortalSuspended, _)),
    MessageCase("EmptyQueryResponse", <<"I", 4:32>>, check_kind(
      EmptyQueryResponse,
      _,
    )),
    MessageCase(
      "CommandComplete",
      <<"C", 15:32, "INSERT 0 3":utf8, 0>>,
      check_tag,
    ),
    MessageCase(
      "ParameterDescription",
      <<"t", 14:32, 2:16, 23:32, 25:32>>,
      check_parameters,
    ),
    MessageCase(
      "RowDescription with a table column and a computed column",
      <<
        "T", 54:32, 2:16, "id":utf8, 0, 16_384:32, 1:16, 23:32, 4:16, -1:32,
        1:16, "?column?":utf8, 0, 0:32, 0:16, 1043:32, -1:16, 24:32, 0:16,
      >>,
      check_columns(False, _),
    ),
    MessageCase(
      "RowDescription of a system column",
      <<
        "T",
        29:32,
        1:16,
        "ctid":utf8,
        0,
        16_384:32,
        -1:16,
        27:32,
        6:16,
        -1:32,
        0:16,
      >>,
      check_columns(True, _),
    ),
    MessageCase(
      "DataRow with a value, a NULL and an empty value",
      <<"D", 20:32, 3:16, 2:32, "42":utf8, -1:32, 0:32>>,
      check_row(False, _),
    ),
    MessageCase("DataRow with no columns", <<"D", 6:32, 0:16>>, check_row(
      True,
      _,
    )),
    MessageCase(
      "FunctionCallResponse with a value",
      <<"V", 10:32, 2:32, "ok":utf8>>,
      check_kind(FunctionCallResponse, _),
    ),
    MessageCase(
      "FunctionCallResponse with NULL",
      <<"V", 8:32, -1:32>>,
      check_kind(FunctionCallResponse, _),
    ),
  ]
}

fn copy_cases() -> List(MessageCase) {
  [
    MessageCase(
      "CopyInResponse in text",
      <<"G", 11:32, 0, 2:16, 0:16, 0:16>>,
      check_kind(CopyInResponse, _),
    ),
    MessageCase(
      "CopyOutResponse in binary",
      <<"H", 11:32, 1, 2:16, 1:16, 1:16>>,
      check_kind(CopyOutResponse, _),
    ),
    MessageCase("CopyBothResponse", <<"W", 7:32, 0, 0:16>>, check_kind(
      CopyBothResponse,
      _,
    )),
    MessageCase("CopyData", <<"d", 10:32, "1\tada\n":utf8>>, check_kind(
      CopyData,
      _,
    )),
    MessageCase("CopyDone", <<"c", 4:32>>, check_kind(CopyDone, _)),
  ]
}

/// A report message: the type byte, the length, then each field as its
/// code byte, its value and a zero byte, then the zero byte that ends the
/// list.
fn report_message(type_byte: String, fields: List(#(String, String))) {
  let body =
    concat([
      concat(map(fields, fn(field) { <<field.0:utf8, field.1:utf8, 0>> })),
      <<0>>,
    ])
  <<type_byte:utf8, { byte_size(body) + 4 }:32, body:bits>>
}

fn report_cases() -> List(MessageCase) {
  [
    MessageCase(
      "ErrorResponse with every field and one of an unknown code",
      report_message("E", [
        #("S", "FEHLER"),
        #("V", "ERROR"),
        #("C", "23505"),
        #("M", "duplicate key"),
        #("D", "Key (id)=(1) already exists."),
        #("H", "Use another id."),
        #("P", "15"),
        #("p", "3"),
        #("q", "SELECT 1"),
        #("W", "SQL function f"),
        #("s", "public"),
        #("t", "users"),
        #("c", "id"),
        #("d", "int4"),
        #("n", "users_pkey"),
        #("F", "nbtinsert.c"),
        #("L", "666"),
        #("R", "_bt_check_unique"),
        #("X", "a field of a later version"),
      ]),
      check_report(
        ServerError(
          severity: ErrorSeverity,
          localized_severity: "FEHLER",
          sql_state: UniqueViolation,
          message: "duplicate key",
          detail: Some("Key (id)=(1) already exists."),
          hint: Some("Use another id."),
          position: Some(15),
          internal_position: Some(3),
          internal_query: Some("SELECT 1"),
          context: Some("SQL function f"),
          schema: Some("public"),
          table: Some("users"),
          column: Some("id"),
          data_type: Some("int4"),
          constraint: Some("users_pkey"),
          file: Some("nbtinsert.c"),
          line: Some(666),
          routine: Some("_bt_check_unique"),
          other_fields: [#(88, "a field of a later version")],
        ),
        _,
      ),
    ),
    MessageCase(
      "NoticeResponse with the fields that are always there",
      report_message("N", [
        #("S", "NOTICE"),
        #("V", "NOTICE"),
        #("C", "00000"),
        #("M", "table t does not exist, skipping"),
      ]),
      check_notice(
        minimal_report("NOTICE", "table t does not exist, skipping", []),
        _,
      ),
    ),
    MessageCase(
      "NoticeResponse with a field given two times",
      report_message("N", [
        #("S", "WARNING"),
        #("V", "WARNING"),
        #("C", "01000"),
        #("M", "first"),
        #("M", "second"),
      ]),
      check_notice(
        ServerNotice(
          ..minimal_report("WARNING", "first", [#(77, "second")]),
          sql_state: Warning,
          severity: WarningSeverity,
        ),
        _,
      ),
    ),
  ]
}

fn minimal_report(
  severity: String,
  text: String,
  other_fields: List(#(Int, String)),
) -> ServerNotice(String) {
  ServerNotice(
    severity: NoticeSeverity,
    localized_severity: severity,
    sql_state: SuccessfulCompletion,
    message: text,
    detail: None,
    hint: None,
    position: None,
    internal_position: None,
    internal_query: None,
    context: None,
    schema: None,
    table: None,
    column: None,
    data_type: None,
    constraint: None,
    file: None,
    line: None,
    routine: None,
    other_fields:,
  )
}

fn error_cases() -> List(ErrorCase) {
  flatten([frame_error_cases(), body_error_cases(), report_error_cases()])
}

fn frame_error_cases() -> List(ErrorCase) {
  [
    ErrorCase("an unknown message type", <<"x", 4:32>>, UnknownMessageType(120)),
    ErrorCase("a length below 4", <<"1", 3:32>>, InvalidMessageLength(49, 3)),
    ErrorCase("a negative length", <<"1", -1:32>>, InvalidMessageLength(49, -1)),
    ErrorCase(
      "a ParseComplete with a body",
      <<"1", 5:32, 0>>,
      InvalidMessageBody(49),
    ),
  ]
}

fn body_error_cases() -> List(ErrorCase) {
  [
    ErrorCase(
      "an Authentication message with an unknown code",
      <<"R", 8:32, 99:32>>,
      UnknownAuthenticationRequest(99),
    ),
    ErrorCase(
      "an AuthenticationOk with bytes after the code",
      <<"R", 9:32, 0:32, 0>>,
      InvalidMessageBody(82),
    ),
    ErrorCase(
      "an Authentication message shorter than its code",
      <<"R", 6:32, 0:16>>,
      InvalidMessageBody(82),
    ),
    ErrorCase(
      "an AuthenticationSASL whose list does not end",
      <<"R", 14:32, 10:32, "SCRAM":utf8, 0>>,
      InvalidMessageBody(82),
    ),
    ErrorCase(
      "a BackendKeyData key of 3 bytes",
      <<"K", 11:32, 1:32, 1, 2, 3>>,
      InvalidSecretKeyLength(3),
    ),
    ErrorCase(
      "a BackendKeyData key of 257 bytes",
      <<"K", 265:32, 1:32, 0:size(2056)>>,
      InvalidSecretKeyLength(257),
    ),
    ErrorCase(
      "a BackendKeyData shorter than a process ID",
      <<"K", 6:32, 1:16>>,
      InvalidMessageBody(75),
    ),
    ErrorCase(
      "a NegotiateProtocolVersion with fewer options than its count",
      <<"v", 12:32, 0:32, 2:32>>,
      InvalidMessageBody(118),
    ),
    ErrorCase(
      "a NegotiateProtocolVersion with bytes after its options",
      <<"v", 13:32, 0:32, 0:32, 0>>,
      InvalidMessageBody(118),
    ),
    ErrorCase(
      "a NegotiateProtocolVersion shorter than its counts",
      <<"v", 8:32, 0:32>>,
      InvalidMessageBody(118),
    ),
    ErrorCase(
      "a ReadyForQuery with an unknown status",
      <<"Z", 5:32, "X">>,
      UnknownTransactionStatus(88),
    ),
    ErrorCase(
      "a ReadyForQuery with two status bytes",
      <<"Z", 6:32, "II">>,
      InvalidMessageBody(90),
    ),
    ErrorCase(
      "a CommandComplete that is not UTF-8",
      <<"C", 6:32, 255, 0>>,
      InvalidUtf8(67),
    ),
    ErrorCase(
      "a CommandComplete without its zero byte",
      <<"C", 6:32, "OK":utf8>>,
      InvalidMessageBody(67),
    ),
    ErrorCase(
      "a ParameterDescription with fewer types than its count",
      <<"t", 10:32, 2:16, 23:32>>,
      InvalidMessageBody(116),
    ),
    ErrorCase(
      "a ParameterDescription without its count",
      <<"t", 5:32, 0>>,
      InvalidMessageBody(116),
    ),
    ErrorCase(
      "a RowDescription with an unknown format code",
      <<"T", 27:32, 1:16, "id":utf8, 0, 0:32, 0:16, 23:32, 4:16, -1:32, 2:16>>,
      UnknownFormatCode(84, 2),
    ),
    ErrorCase(
      "a RowDescription whose column ends early",
      <<"T", 13:32, 1:16, "id":utf8, 0, 0:32>>,
      InvalidMessageBody(84),
    ),
    ErrorCase(
      "a RowDescription without its count",
      <<"T", 5:32, 0>>,
      InvalidMessageBody(84),
    ),
    ErrorCase(
      "a DataRow with a length of -2",
      <<"D", 10:32, 1:16, -2:32>>,
      InvalidMessageBody(68),
    ),
    ErrorCase(
      "a DataRow without its count",
      <<"D", 5:32, 0>>,
      InvalidMessageBody(68),
    ),
    ErrorCase(
      "a FunctionCallResponse with bytes after its value",
      <<"V", 9:32, -1:32, 0>>,
      InvalidMessageBody(86),
    ),
    ErrorCase(
      "a CopyInResponse with an unknown overall format",
      <<"G", 7:32, 2, 0:16>>,
      UnknownFormatCode(71, 2),
    ),
    ErrorCase(
      "a CopyOutResponse with an unknown column format",
      <<"H", 9:32, 0, 1:16, 5:16>>,
      UnknownFormatCode(72, 5),
    ),
    ErrorCase(
      "a CopyInResponse with fewer formats than its count",
      <<"G", 9:32, 0, 2:16, 0:16>>,
      InvalidMessageBody(71),
    ),
    ErrorCase(
      "a CopyBothResponse without its count",
      <<"W", 5:32, 0>>,
      InvalidMessageBody(87),
    ),
    ErrorCase(
      "a NotificationResponse shorter than a process ID",
      <<"A", 6:32, 1:16>>,
      InvalidMessageBody(65),
    ),
    ErrorCase(
      "a ParameterStatus without a value",
      <<"S", 9:32, "name":utf8, 0>>,
      InvalidMessageBody(83),
    ),
  ]
}

fn report_error_cases() -> List(ErrorCase) {
  [
    ErrorCase(
      "an ErrorResponse without its severity",
      report_message("E", [#("S", "ERROR"), #("C", "XX000"), #("M", "m")]),
      MissingReportField(69, 86),
    ),
    ErrorCase(
      "an ErrorResponse without its localized severity",
      report_message("E", [#("V", "ERROR"), #("C", "XX000"), #("M", "m")]),
      MissingReportField(69, 83),
    ),
    ErrorCase(
      "an ErrorResponse without its SQLSTATE",
      report_message("E", [#("S", "ERROR"), #("V", "ERROR"), #("M", "m")]),
      MissingReportField(69, 67),
    ),
    ErrorCase(
      "a NoticeResponse without its message",
      report_message("N", [#("S", "NOTICE"), #("V", "NOTICE"), #("C", "00000")]),
      MissingReportField(78, 77),
    ),
    ErrorCase(
      "an ErrorResponse with a position that is not a number",
      report_message("E", [
        #("S", "ERROR"),
        #("V", "ERROR"),
        #("C", "42601"),
        #("M", "syntax error"),
        #("P", "near"),
      ]),
      InvalidReportNumber(69, 80, "near"),
    ),
    ErrorCase(
      "an ErrorResponse whose field list does not end",
      <<"E", 11:32, "S":utf8, "ERROR":utf8, 0>>,
      InvalidMessageBody(69),
    ),
  ]
}

fn answer_tests() {
  [
    check_answer(
      "starts a handshake after S and rejects a non-TLS record",
      NotTls,
      TlsAlert("unexpected_message"),
    ),
    check_answer(
      "refuses bytes after an S",
      SslReply(<<"S", 1, 2>>),
      BytesBeforeTlsHandshake,
    ),
    check_answer("reads N as refused", SslReply(<<"N">>), ServerHasNoTls),
    check_answer(
      "keeps no text from an unauthenticated ErrorResponse",
      SslReply(<<"E", 0, 0, 0, 9, "private">>),
      TlsRequestAnsweredWithError,
    ),
    it("waits until the connection deadline when no answer arrives", fn() {
      // Act
      let result =
        tls_refusal(start_fake_server(SslReply(<<>>)), ConnectTimedOut(
          "localhost",
          _,
        ))

      // Assert
      result
      |> should
      |> be_ok
      |> be_equal_parts
      |> or_fail_with("Expected the connection deadline")
    }),
    check_answer(
      "rejects a GSS encryption answer to an SSLRequest",
      SslReply(<<"G">>),
      UnexpectedTlsAnswer(71),
    ),
    check_answer(
      "never treats a G with trailing bytes as TLS",
      SslReply(<<"G", 1, 2>>),
      UnexpectedTlsAnswer(71),
    ),
    check_answer(
      "rejects a second S before the handshake",
      SslReply(<<"S", "S">>),
      BytesBeforeTlsHandshake,
    ),
  ]
}

fn check_answer(name, peer, expected) {
  it(name, fn() {
    // Act
    let actual = tls_failure(peer)

    // Assert
    actual
    |> should
    |> be_ok
    |> be_equal(ConnectFailed(TlsFailed(expected)))
    |> or_fail_with("Expected the typed negotiation failure")
  })
}
