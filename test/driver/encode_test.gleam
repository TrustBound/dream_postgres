//// Verify the supported frontend frames at the PostgreSQL socket.
//// Peers require the actual message bytes before returning their reply.
//// The server supplies cancellation keys, parameter types and result widths.

import dream_postgres/error.{
  ConnectFailed, EncodeFailed, InvalidSecretKeyLength, MessageTooLong,
  ParameterCountMismatch, RequestNotWritable, TlsFailed, UndecodableLoginMessage,
  UnexpectedTlsAnswer, UnsupportedLoginMethod, ZeroByteInString,
}
import dream_postgres/raw.{
  CommandResult, ParameterDescription, StatementDescription,
}
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import driver/fake_server.{SslReply}
import fixtures/copy_wire.{read_abandoned_input, read_pieces}
import fixtures/member_health.{read_shutdown}
import fixtures/protocol_peer.{
  invalid_query, invalid_sql, login_failure, tls_failure,
}
import fixtures/query_frames.{
  read_empty_bind, read_eviction, read_mixed_parameters, read_named_prepare,
  read_simple, read_unnamed,
}
import fixtures/recorded_peer.{check_cancel_key}
import fixtures/statement_outcomes.{
  check_input_count, check_output_count, read_excess_parameters,
  read_oversized_binding,
}
import gleam/bit_array.{byte_size}
import gleam/int.{to_string}
import gleam/list.{map}

/// Verify the protocol from public calls through a local peer.
pub fn tests() -> TestSuite {
  describe("dream_postgres/internal/driver/encode", [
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

    group("cancellation requests", [
      cancel_test("four bytes", 4321, <<1, 2, 3, 4>>),
      cancel_test("32 bytes", 4321, <<7:256>>),
      cancel_test("the smallest process ID", 0, <<1, 2, 3, 4>>),
      cancel_test("the largest process ID", 4_294_967_295, <<1, 2, 3, 4>>),
      cancel_test("the largest secret", 42, <<1:2048>>),
      invalid_key_test(3),
      invalid_key_test(257),
    ]),
    group("query frames", query_tests()),
    group(
      "parameter and format counts",
      map([32_767, 32_768, 65_535], count_tests),
    ),
    group(
      "stream framing",
      map([1, 7, 127, 1024, 32_768, 65_508, 65_511, 65_536], copy_test),
    ),
    group("encoding errors", error_tests()),
  ])
}

fn cancel_test(name, id, secret) {
  it("sends a CancelRequest with " <> name, fn() {
    // Arrange
    let key = <<id:32, secret:bits>>
    let login = key_reply(key)
    // Act
    let answer = check_cancel_key(login, key)
    // Assert
    answer
    |> should
    |> be_equal(Ok(byte_size(secret)))
    |> or_fail_with("Expected exactly the backend PID and key")
  })
}

fn invalid_key_test(size) {
  it(
    "rejects a " <> to_string(size) <> "-byte secret before cancellation",
    fn() {
      // Arrange
      let key = <<1:32, 0:size(size * 8)>>
      // Act
      let answer = login_failure(key_reply(key))
      // Assert
      answer
      |> should
      |> be_equal(
        Ok(ConnectFailed(UndecodableLoginMessage(InvalidSecretKeyLength(size)))),
      )
      |> or_fail_with("Expected a rejected backend key")
    },
  )
}

fn key_reply(key) {
  <<"R", 8:32, 0:32, "K", { byte_size(key) + 4 }:32, key:bits, "Z", 5:32, "I">>
}

fn copy_test(size) {
  it(
    "writes a " <> to_string(size) <> "-byte field through CopyDone and Sync",
    fn() {
      // Act
      let answer = read_pieces(size)
      // Assert
      answer
      |> should
      |> be_equal(Ok(Ok(1)))
      |> or_fail_with("Expected complete binary COPY frames")
    },
  )
}

fn count_tests(count) {
  group(to_string(count), [
    it("sends the exact number of binary parameters", fn() {
      // Act
      let actual = check_input_count(count)
      // Assert
      actual
      |> should
      |> be_equal(Ok(0))
      |> or_fail_with("Expected matching value and format counts")
    }),
    it("requests a text format for each column", fn() {
      // Act
      let actual = check_output_count(count)
      // Assert
      actual
      |> should
      |> be_equal(Ok(0))
      |> or_fail_with("Expected the exact output count")
    }),
  ])
}

fn query_tests() {
  [
    it(
      "sends a named Parse without type hints and describe the statement",
      fn() {
        // Act
        let answer = read_named_prepare()
        // Assert
        answer
        |> should
        |> be_equal(Ok(StatementDescription([ParameterDescription(23)], [])))
        |> or_fail_with(
          "Expected the client to send a named Parse without type hints and describe the statement",
        )
      },
    ),
    it("binds binary, text and NULL values in order", fn() {
      // Act
      let answer = read_mixed_parameters()
      // Assert
      answer
      |> should
      |> be_equal(
        Ok(#(
          #(
            StatementDescription(
              [
                ParameterDescription(23),
                ParameterDescription(25),
                ParameterDescription(23),
              ],
              [],
            ),
            CommandResult([], "DELETE 1", 1),
          ),
          1,
        )),
      )
      |> or_fail_with(
        "Expected the client to bind binary, text and NULL values in order",
      )
    }),
    it("writes zero counts for an empty Bind then Execute and Sync", fn() {
      // Act
      let answer = read_empty_bind()
      // Assert
      answer
      |> should
      |> be_equal(Ok(1))
      |> or_fail_with(
        "Expected the client to write zero counts for an empty Bind then Execute and Sync",
      )
    }),
    it("describes the unnamed portal with no row limit", fn() {
      // Act
      let answer = read_unnamed()
      // Assert
      answer
      |> should
      |> be_equal(Ok([5]))
      |> or_fail_with(
        "Expected the client to describe the unnamed portal with no row limit",
      )
    }),
    it("closes the evicted statement before the next Parse", fn() {
      // Act
      let answer = read_eviction()
      // Assert
      answer
      |> should
      |> be_equal(Ok(1))
      |> or_fail_with(
        "Expected the client to close the evicted statement before the next Parse",
      )
    }),
    it("sends a zero-terminated Query", fn() {
      // Act
      let answer =
        read_simple("SELECT 1", <<"C", 13:32, "SELECT 1", 0, "Z", 5:32, "I">>)
      // Assert
      answer
      |> should
      |> be_equal(Ok([CommandResult([], "SELECT 1", 1)]))
      |> or_fail_with("Expected the client to send a zero-terminated Query")
    }),
    it("ends the connection with exactly one Terminate", fn() {
      // Act
      let answer = read_shutdown()
      // Assert
      answer
      |> should
      |> be_equal(Ok(<<"X", 4:32>>))
      |> or_fail_with(
        "Expected the client to end the connection with exactly one Terminate",
      )
    }),
  ]
}

fn error_tests() {
  [
    it("refuses 65536 values without truncating the Bind count", fn() {
      // Act
      let answer = read_excess_parameters()
      // Assert
      answer
      |> should
      |> be_equal(Ok(ParameterCountMismatch(0, 65_536)))
      |> or_fail_with("Expected the original number of values")
    }),
    it("refuses a zero byte in simple SQL", fn() {
      // Act
      let answer = invalid_sql()
      // Assert
      answer
      |> should
      |> be_equal(Ok(RequestNotWritable(ZeroByteInString("query"))))
      |> or_fail_with("Expected the client to refuse a zero byte in simple SQL")
    }),
    it("refuses a zero byte in Parse", fn() {
      // Act
      let answer = invalid_query()
      // Assert
      answer
      |> should
      |> be_equal(Ok(RequestNotWritable(ZeroByteInString("query"))))
      |> or_fail_with("Expected the client to refuse a zero byte in Parse")
    }),
    it("rejects a frame one byte above the 32-bit length limit", fn() {
      // Act
      let answer = read_oversized_binding(False)
      // Assert
      answer
      |> should
      |> be_equal(Ok(RequestNotWritable(MessageTooLong(2_147_483_648))))
      |> or_fail_with(
        "Expected the client to reject a frame one byte above the 32-bit length limit",
      )
    }),
    it("sends CopyFail and Sync after a row cannot be encoded", fn() {
      // Act
      let answer = read_abandoned_input()
      // Assert
      answer
      |> should
      |> be_equal(
        Ok(Error(EncodeFailed(1, "3000000000 is out of range for int4"))),
      )
      |> or_fail_with(
        "Expected the client to send CopyFail and Sync after a row cannot be encoded",
      )
    }),
  ]
}
