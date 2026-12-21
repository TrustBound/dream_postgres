//// Tests for `dream_postgres/internal/driver/encode`: the exact bytes of every
//// frontend message, written out from the layouts of the PostgreSQL
//// documentation ("Message Formats"), and each value that a layout cannot
//// hold.

import dream_postgres/error.{
  type RequestFault, ConnectFailed, NumberOutOfRange, SecretKeyLengthOutOfRange,
  TlsFailed, TooManyItems, UnexpectedTlsAnswer, UnsupportedLoginMethod,
  ZeroByteInString,
}
import dream_postgres/internal/driver/encode.{encode, serialize_length_field}
import dream_postgres/internal/driver/message.{
  type FrontendMessage, BinaryFormat, Bind, CancelRequest, Close, CopyData,
  CopyDone, CopyFail, Describe, Execute, Flush, FunctionCall, Parse, Portal,
  Query, Statement, Sync, Terminate, TextFormat,
}
import dream_postgres/internal/driver/session_text.{utf8_text}
import dream_postgres/raw.{Binary, Null, Text}
import dream_test/matchers.{be_equal, be_error, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import driver/fake_server.{SslReply}
import fixtures/protocol_peer.{login_failure, tls_failure}
import gleam/list.{flatten, map, repeat}

type MessageCase {
  MessageCase(name: String, message: FrontendMessage(String), bytes: BitArray)
}

type ErrorCase {
  ErrorCase(name: String, message: FrontendMessage(String), error: RequestFault)
}

/// The tests of the encoder.
pub fn tests() -> TestSuite {
  describe("dream_postgres/internal/driver/encode", [
    group(
      "the bytes of each frontend message",
      map(message_cases(), bytes_test),
    ),
    group("startup negotiation", [
      it("sends exactly the eight bytes of SSLRequest before startup", fn() {
        // Act
        let actual = tls_failure(SslReply(<<"X">>))

        // Assert
        actual
        |> should
        |> be_ok
        |> be_equal(ConnectFailed(TlsFailed(UnexpectedTlsAnswer(88))))
        |> or_fail_with("Expected X after the exact SSLRequest")
      }),
      it(
        "rejects GSSAPI authentication instead of sending a GSS response",
        fn() {
          // Act
          let actual = login_failure(<<"R", 8:32, 7:32>>)

          // Assert
          actual
          |> should
          |> be_ok
          |> be_equal(ConnectFailed(UnsupportedLoginMethod("GSSAPI")))
          |> or_fail_with("Expected a refusal of GSSAPI")
        },
      ),
      it("rejects SSPI authentication before sending a password", fn() {
        // Act
        let actual = login_failure(<<"R", 8:32, 9:32>>)

        // Assert
        actual
        |> should
        |> be_ok
        |> be_equal(ConnectFailed(UnsupportedLoginMethod("SSPI")))
        |> or_fail_with("Expected a refusal of SSPI")
      }),
    ]),
    group("values that a layout cannot hold", map(error_cases(), error_test)),
    group("the 32-bit length field", length_field_tests()),
  ])
}

fn bytes_test(test_case: MessageCase) {
  it(test_case.name, fn() {
    // Act
    let bytes = encode(test_case.message, utf8_text())

    // Assert
    bytes
    |> should
    |> be_ok
    |> be_equal(test_case.bytes)
    |> or_fail_with("Expected the bytes of " <> test_case.name)
  })
}

fn error_test(test_case: ErrorCase) {
  it(test_case.name, fn() {
    // Act
    let bytes = encode(test_case.message, utf8_text())

    // Assert
    bytes
    |> should
    |> be_error
    |> be_equal(test_case.error)
    |> or_fail_with("Expected an error for " <> test_case.name)
  })
}

fn message_cases() -> List(MessageCase) {
  flatten([startup_cases(), query_cases(), copy_cases()])
}

fn startup_cases() -> List(MessageCase) {
  [
    MessageCase(
      "a CancelRequest with a 4-byte key",
      CancelRequest(4321, <<1, 2, 3, 4>>),
      <<16:32, 1234:16, 5678:16, 4321:32, 1, 2, 3, 4>>,
    ),
    MessageCase(
      "a CancelRequest with a 32-byte key of protocol 3.2",
      CancelRequest(4321, <<7:256>>),
      <<44:32, 1234:16, 5678:16, 4321:32, 7:256>>,
    ),
    MessageCase("a Terminate", Terminate, <<"X", 4:32>>),
  ]
}

fn query_cases() -> List(MessageCase) {
  [
    MessageCase(
      "a Parse with two parameter types",
      Parse("find_user", "SELECT $1, $2", [23, 0]),
      <<
        "P", 38:32, "find_user":utf8, 0, "SELECT $1, $2":utf8, 0, 2:16, 23:32,
        0:32,
      >>,
    ),
    MessageCase(
      "a Bind with a binary, a text and a NULL parameter",
      Bind(
        "",
        "find_user",
        [Binary(<<0, 0, 0, 7>>), Text(<<"ada":utf8>>), Null],
        [
          BinaryFormat,
          TextFormat,
        ],
      ),
      <<
        "B", 50:32, 0, "find_user":utf8, 0, 3:16, 1:16, 0:16, 0:16, 3:16, 4:32,
        0, 0, 0, 7, 3:32, "ada":utf8, -1:32, 2:16, 1:16, 0:16,
      >>,
    ),
    MessageCase(
      "a Bind with no parameters and no result formats",
      Bind("portal", "", [], []),
      <<"B", 18:32, "portal":utf8, 0, 0, 0:16, 0:16, 0:16>>,
    ),
    MessageCase("a Describe of a statement", Describe(Statement("find_user")), <<
      "D",
      15:32,
      "S",
      "find_user":utf8,
      0,
    >>),
    MessageCase("a Describe of the unnamed portal", Describe(Portal("")), <<
      "D",
      6:32,
      "P",
      0,
    >>),
    MessageCase("an Execute with a row limit", Execute("", 100), <<
      "E",
      9:32,
      0,
      100:32,
    >>),
    MessageCase("a Sync", Sync, <<"S", 4:32>>),
    MessageCase("a Flush", Flush, <<"H", 4:32>>),
    MessageCase("a Close of a statement", Close(Statement("find_user")), <<
      "C",
      15:32,
      "S",
      "find_user":utf8,
      0,
    >>),
    MessageCase("a Close of a portal", Close(Portal("p1")), <<
      "C",
      8:32,
      "P",
      "p1":utf8,
      0,
    >>),
    MessageCase("a Query", Query("SELECT 1"), <<"Q", 13:32, "SELECT 1":utf8, 0>>),
    MessageCase(
      "a FunctionCall with a text argument and a binary result",
      FunctionCall(1598, [Text(<<"x":utf8>>)], BinaryFormat),
      <<"F", 21:32, 1598:32, 1:16, 0:16, 1:16, 1:32, "x":utf8, 1:16>>,
    ),
  ]
}

fn copy_cases() -> List(MessageCase) {
  [
    MessageCase("a CopyData", CopyData(<<"1\tada\n":utf8>>), <<
      "d",
      10:32,
      "1\tada\n":utf8,
    >>),
    MessageCase("a CopyDone", CopyDone, <<"c", 4:32>>),
    MessageCase("a CopyFail", CopyFail("stopped"), <<
      "f",
      12:32,
      "stopped":utf8,
      0,
    >>),
  ]
}

fn error_cases() -> List(ErrorCase) {
  [
    ErrorCase(
      "a zero byte in a Query",
      Query("SELECT 1\u{0000}"),
      ZeroByteInString("query"),
    ),
    ErrorCase(
      "a CancelRequest key of 3 bytes",
      CancelRequest(1, <<1, 2, 3>>),
      SecretKeyLengthOutOfRange(3),
    ),
    ErrorCase(
      "a CancelRequest key of 257 bytes",
      CancelRequest(1, <<0:size(2056)>>),
      SecretKeyLengthOutOfRange(257),
    ),
    ErrorCase(
      "a negative process ID",
      CancelRequest(-1, <<1, 2, 3, 4>>),
      NumberOutOfRange("process_id", -1),
    ),
    ErrorCase(
      "a process ID above 32 bits",
      CancelRequest(4_294_967_296, <<1, 2, 3, 4>>),
      NumberOutOfRange("process_id", 4_294_967_296),
    ),
    ErrorCase(
      "a negative type OID in a Parse",
      Parse("", "SELECT $1", [-1]),
      NumberOutOfRange("object id", -1),
    ),
    ErrorCase(
      "65536 parameter types in a Parse",
      Parse("", "SELECT 1", repeat(0, 65_536)),
      TooManyItems("parameter_type_ids", 65_536),
    ),
    ErrorCase(
      "65536 parameters in a Bind",
      Bind("", "", repeat(Null, 65_536), []),
      TooManyItems("parameters", 65_536),
    ),
    ErrorCase(
      "65536 result formats in a Bind",
      Bind("", "", [], repeat(TextFormat, 65_536)),
      TooManyItems("result_formats", 65_536),
    ),
    ErrorCase(
      "a negative row limit",
      Execute("", -1),
      NumberOutOfRange("row_limit", -1),
    ),
    ErrorCase(
      "a row limit above 31 bits",
      Execute("", 2_147_483_648),
      NumberOutOfRange("row_limit", 2_147_483_648),
    ),
    ErrorCase(
      "a negative function OID",
      FunctionCall(-5, [], TextFormat),
      NumberOutOfRange("object id", -5),
    ),
  ]
}

fn length_field_tests() {
  [
    it("writes the largest length, 2147483647", fn() {
      // Act
      let bytes = serialize_length_field(2_147_483_647)

      // Assert
      bytes
      |> should
      |> be_ok
      |> be_equal(<<127, 255, 255, 255>>)
      |> or_fail_with("Expected the bytes 127, 255, 255, 255")
    }),
    it("refuses one more than the largest length", fn() {
      // Act
      let bytes = serialize_length_field(2_147_483_648)

      // Assert
      bytes
      |> should
      |> be_error
      |> be_equal(2_147_483_648)
      |> or_fail_with("Expected the length 2147483648")
    }),
  ]
}
