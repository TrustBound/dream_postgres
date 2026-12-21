//// Observe COPY through the public API and the exact v3 frames sent to
//// a test peer, including cancellation on a separate socket.

import dream_postgres/error.{
  AwaitingParseComplete, CommandComplete, CopyInResponse, CopyNotStarted,
  CopyingIn, DecodeFailed, EncodeFailed, ErrorSeverity, QueryTimeout, Server,
  ServerError, UnexpectedServerMessage,
}
import dream_postgres/sql_state.{InvalidTextRepresentation}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/copy_wire.{
  read_abandoned_input, read_abandoned_output, read_complete, read_early_error,
  read_export, read_fatal, read_import, read_input_cancel,
  read_interrupted_write, read_invalid_count, read_late_error,
  read_output_cancel, read_pieces, read_premature, read_quiet_import,
  read_refusal, read_reversed, read_statement,
}
import fixtures/reported_errors.{shutdown_error}

/// The COPY exchange observed by a PostgreSQL server and the application.
pub fn tests() -> TestSuite {
  describe("dream_postgres/internal/driver/query/copy_step", [
    group("COPY FROM STDIN", copy_in_tests()),
    group("COPY TO STDOUT", copy_out_tests()),
    group("other statements", other_statement_tests()),
  ])
}

fn copy_in_tests() {
  [
    it("sends Parse, Bind, Execute and Sync", fn() {
      // Act
      let actual = read_import()
      // Assert
      actual
      |> should
      |> be_equal(Ok(Ok(2)))
      |> or_fail_with(
        "Expected that the client sends Parse, Bind, Execute and Sync",
      )
    }),
    it(
      "tells the start, ends with CopyDone and Sync, and gives the count",
      fn() {
        // Act
        let actual = read_complete()
        // Assert
        actual
        |> should
        |> be_equal(Ok(Ok(2)))
        |> or_fail_with(
          "Expected that the client tells the start, ends with CopyDone and Sync, and gives the count",
        )
      },
    ),
    it("sends Sync after a server error in the middle of the data", fn() {
      // Act
      let actual = read_early_error()
      // Assert
      actual
      |> should
      |> be_equal(Ok(Error(Server(invalid_row()))))
      |> or_fail_with(
        "Expected that the client sends Sync after a server error in the middle of the data",
      )
    }),
    it(
      "does not send CopyDone after a server error during the last write",
      fn() {
        // Act
        let actual = read_interrupted_write()
        // Assert
        actual
        |> should
        |> be_equal(Ok(Error(Server(invalid_row()))))
        |> or_fail_with(
          "Expected the first server error and a single Sync after the data",
        )
      },
    ),
    it("sends no second Sync for an error after the CopyDone", fn() {
      // Act
      let actual = read_late_error()
      // Assert
      actual
      |> should
      |> be_equal(Ok(Error(Server(invalid_row()))))
      |> or_fail_with(
        "Expected that the client sends no second Sync for an error after the CopyDone",
      )
    }),
    it("abandons the data with CopyFail and Sync", fn() {
      // Act
      let actual = read_abandoned_input()
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(Error(EncodeFailed(1, "3000000000 is out of range for int4"))),
      )
      |> or_fail_with(
        "Expected that the client abandons the data with CopyFail and Sync",
      )
    }),
    it("sends CopyFail and Sync at the start of an abandoned COPY", fn() {
      // Act
      let actual = read_input_cancel(True, True)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Error(QueryTimeout(True))))
      |> or_fail_with(
        "Expected that the client sends CopyFail and Sync at the start of an abandoned COPY",
      )
    }),
    it("waits for the server to take the cancel before sending CopyFail", fn() {
      // Act
      let actual = read_input_cancel(False, True)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Error(QueryTimeout(True))))
      |> or_fail_with(
        "Expected that the client waits for the server to take the cancel before sending CopyFail",
      )
    }),
    it(
      "sends no bytes at the deadline and distinguishes an unconfirmed cancel",
      fn() {
        // Act
        let actual = read_input_cancel(False, False)
        // Assert
        actual
        |> should
        |> be_equal(Ok(Error(QueryTimeout(False))))
        |> or_fail_with(
          "Expected that the client sends no bytes at the deadline and distinguishes an unconfirmed cancel",
        )
      },
    ),
    it("takes no data before the start of a COPY FROM STDIN", fn() {
      // Act
      let actual = read_quiet_import(True)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Ok(2)))
      |> or_fail_with(
        "Expected that the client takes no data before the start of a COPY FROM STDIN",
      )
    }),
    it("sends an empty field between the start and CopyDone", fn() {
      // Act
      let actual = read_pieces(0)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Ok(1)))
      |> or_fail_with(
        "Expected that the client sends an empty field between the start and CopyDone",
      )
    }),
    it("takes no data after the app finished the COPY", fn() {
      // Act
      let actual = read_quiet_import(False)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Ok(2)))
      |> or_fail_with(
        "Expected that the client takes no data after the app finished the COPY",
      )
    }),
    it("frames a chunk as CopyData", fn() {
      // Act
      let actual = read_pieces(2)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Ok(1)))
      |> or_fail_with("Expected that the client frames a chunk as CopyData")
    }),
    it("frames a chunk longer than the piece limit as two CopyData", fn() {
      // Act
      let actual = read_pieces(65_510)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Ok(1)))
      |> or_fail_with(
        "Expected that the client frames a chunk longer than the piece limit as two CopyData",
      )
    }),
    it("does not append an empty CopyData after a full piece", fn() {
      // Act
      let actual = read_pieces(65_509)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Ok(1)))
      |> or_fail_with(
        "Expected that the client does not append an empty CopyData after a full piece",
      )
    }),
    it("refuses an invalid COPY count after CopyDone", fn() {
      // Act
      let actual = read_invalid_count()
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(Error(UnexpectedServerMessage(CommandComplete, CopyingIn))),
      )
      |> or_fail_with(
        "Expected that the client refuses an invalid COPY count after CopyDone",
      )
    }),
    it("ends at once on a FATAL error", fn() {
      // Act
      let actual = read_fatal()
      // Assert
      actual
      |> should
      |> be_equal(Ok(Error(Server(shutdown_error()))))
      |> or_fail_with("Expected that the client ends at once on a FATAL error")
    }),
    it("drains an unexpected COPY TO STDOUT without storing a row", fn() {
      // Act
      let actual = read_reversed()
      // Assert
      actual
      |> should
      |> be_equal(Ok(Error(CopyNotStarted(True))))
      |> or_fail_with(
        "Expected that the client drains an unexpected COPY TO STDOUT without storing a row",
      )
    }),
  ]
}

fn copy_out_tests() {
  [
    it("delivers the rows in order and preserves a notice between them", fn() {
      // Act
      let actual = read_export()
      // Assert
      actual
      |> should
      |> be_equal(Ok(#([1, 2], "hello")))
      |> or_fail_with(
        "Expected that the client delivers the rows in order and preserves a notice between them",
      )
    }),
    it("drops the rows after the app gave up the COPY", fn() {
      // Act
      let actual = read_abandoned_output()
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(#(Error(DecodeFailed(1, "id", "1 bytes are not a int4 value")), [1])),
      )
      |> or_fail_with(
        "Expected that the client drops the rows after the app gave up the COPY",
      )
    }),
    it("drops the rows after the deadline", fn() {
      // Act
      let actual = read_output_cancel(False)
      // Assert
      actual
      |> should
      |> be_equal(Ok(#(Error(QueryTimeout(False)), [])))
      |> or_fail_with(
        "Expected that the client drops the rows after the deadline",
      )
    }),
    it("tells no start of a COPY that the app gave up before it", fn() {
      // Act
      let actual = read_output_cancel(True)
      // Assert
      actual
      |> should
      |> be_equal(Ok(#(Error(QueryTimeout(False)), [])))
      |> or_fail_with(
        "Expected that the client tells no start of a COPY that the app gave up before it",
      )
    }),
    it("refuses a COPY FROM STDIN with CopyFail and Sync", fn() {
      // Act
      let actual = read_refusal(False, False)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Error(CopyNotStarted(True))))
      |> or_fail_with(
        "Expected that the client refuses a COPY FROM STDIN with CopyFail and Sync",
      )
    }),
    it(
      "reports an unexpected COPY FROM STDIN after draining the server error",
      fn() {
        // Act
        let actual = read_refusal(False, True)
        // Assert
        actual
        |> should
        |> be_equal(Ok(Error(CopyNotStarted(False))))
        |> or_fail_with(
          "Expected that the client reports an unexpected COPY FROM STDIN after draining the server error",
        )
      },
    ),
  ]
}

fn other_statement_tests() {
  [
    it("distinguishes a statement with rows from a COPY", fn() {
      // Act
      let actual = read_statement()
      // Assert
      actual
      |> should
      |> be_equal(Ok(Error(CopyNotStarted(True))))
      |> or_fail_with(
        "Expected that the client distinguishes a statement with rows from a COPY",
      )
    }),
    it("refuses a copy in both directions with CopyDone and Sync", fn() {
      // Act
      let actual = read_refusal(True, False)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Error(CopyNotStarted(True))))
      |> or_fail_with(
        "Expected that the client refuses a copy in both directions with CopyDone and Sync",
      )
    }),
    it("refuses a CopyInResponse before the ParseComplete", fn() {
      // Act
      let actual = read_premature()
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(
          Error(UnexpectedServerMessage(CopyInResponse, AwaitingParseComplete)),
        ),
      )
      |> or_fail_with(
        "Expected that the client refuses a CopyInResponse before the ParseComplete",
      )
    }),
  ]
}

fn invalid_row() {
  ServerError(
    ..shutdown_error(),
    severity: ErrorSeverity,
    localized_severity: "ERROR",
    sql_state: InvalidTextRepresentation,
    message: "invalid input syntax for type integer: \"x\"",
  )
}
