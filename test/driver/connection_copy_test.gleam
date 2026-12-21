//// COPY on each supported PostgreSQL version through one checked out
//// public session. Failures must preserve their reasons and the table,
//// transaction and backend must reflect what the server actually saw.

import dream_postgres/error.{
  ClosedByServer, ConnectionLost, ConnectionProcessDown, CopyNotRunning,
  CopyNotStarted, EncodeFailed, QueryTimeout, RequestNotWritable, Server,
  ZeroByteInString,
}
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/types.{Test}
import dream_test/unit.{describe, group, it}
import driver/servers.{type Server as Database, driver_servers}
import fixtures/copy_boundary.{
  read_ended_caller, read_ended_import, read_failed_write, read_interrupted,
  read_slow_export,
}
import fixtures/copy_callbacks.{
  read_aborted, read_binary, read_completed, read_drain, read_failed_rows,
  read_large_row, read_memory, read_missing_table, read_special_text,
  read_stray_signal, store_rows,
}
import fixtures/copy_interruptions.{
  read_chunk_timeout, read_closed_copy, read_copy_timeout, read_invalid_copy,
}
import fixtures/copy_users.{ids}
import fixtures/copy_wire.{
  read_abandoned_input, read_fatal, read_input_cancel, read_output_cancel,
  read_refusal, read_reversed, read_statement,
}
import fixtures/pool_faults.{read_lost_copy}
import fixtures/reported_errors.{shutdown_error}
import gleam/int.{to_string}
import gleam/list.{length, map}
import gleam/option.{Some}
import matchers/within_memory.{within_memory}

const memory_bound = 2_000_000

/// Exercise streaming, callbacks, transaction state and network failures.
pub fn tests() -> TestSuite {
  describe("dream_postgres/internal/driver/connection COPY", [
    group("on each server", map(driver_servers(), server_tests)),
    group("refusals and failures", failure_tests()),
    group("caller and session lifetime", interruption_tests()),
    group("cancellation", cancel_tests()),
    group("memory", [
      memory_test("loads one million rows", True, 0),
      memory_test("reads one million rows", False, 1),
    ]),
  ])
}

fn server_tests(server: Database) {
  let port = server.port
  group("PostgreSQL " <> to_string(server.version), [
    group("storing", [
      round_trip("with a deadline", port, True, [1, 2, 3]),
      round_trip("without a deadline", port, False, [1, 2, 3]),
      round_trip("no input", port, True, []),
      round_trip("several frames", port, True, ids(10_000)),
      it("reads a row longer than one socket read", fn() {
        // Act
        let actual = read_large_row(port)
        // Assert
        actual
        |> should
        |> be_equal(Ok([4_000_000]))
        |> or_fail_with("Expected the whole field")
      }),
      it("preserves commas, newlines, tabs and quotes", fn() {
        // Act
        let actual = read_special_text(port)
        // Assert
        actual
        |> should
        |> be_equal(Ok(#(2, [#(1, "a,\t\nb"), #(2, "\"quotes\"")])))
        |> or_fail_with("Expected the original text")
      }),
      it("preserves arbitrary octets in binary fields", fn() {
        // Arrange
        let bytes = <<0, 1, 2, 255, 128, 0>>
        // Act
        let actual = read_binary(port, bytes)
        // Assert
        actual
        |> should
        |> be_equal(Ok(#(1, [bytes])))
        |> or_fail_with("Expected unchanged bytes")
      }),
    ]),
    group("transactions", transaction_tests(port)),
    group("failures", server_failures(port)),
  ])
}

fn round_trip(name, port, timed, values) {
  it(name, fn() {
    // Act
    let result = store_rows(port, timed, values)
    // Assert
    result
    |> should
    |> be_equal(Ok(#(length(values), values)))
    |> or_fail_with("Expected the stored count and every returned row")
  })
}

fn transaction_tests(port) {
  [
    transaction_test("COMMIT", port, [1, 2, 3]),
    transaction_test("ROLLBACK", port, []),
    it("aborts the transaction after a producer failure", fn() {
      // Act
      let result = read_aborted(port)
      // Assert
      result
      |> should
      |> be_equal(Ok(#("encode", "25P02", [])))
      |> or_fail_with("Expected rollback after a failed COPY")
    }),
    it(
      "drains remaining rows and keeps the transaction usable after a reader failure",
      fn() {
        // Act
        let result = read_drain(port)
        // Assert
        result
        |> should
        |> be_equal(Ok(#("null", 42)))
        |> or_fail_with("Expected a working transaction on the same backend")
      },
    ),
  ]
}

fn transaction_test(ending, port, expected) {
  it(ending, fn() {
    // Act
    let result = read_completed(port, ending)
    // Assert
    result
    |> should
    |> be_equal(Ok(#(3, expected)))
    |> or_fail_with("Expected the count and rows after " <> ending)
  })
}

fn server_failures(port) {
  [
    failed_import(
      "the server rejects a check constraint",
      port,
      [1, -1, 2],
      "23514",
    ),
    failed_import(
      "a producer fails after one row",
      port,
      [1, 3_000_000_000],
      "encode",
    ),
    failed_import("a constraint rejects the last row", port, [1, 2, 0], "23514"),
    it("preserves the missing target code", fn() {
      // Act
      let result = read_missing_table(port)
      // Assert
      result
      |> should
      |> be_equal(Ok("42P01"))
      |> or_fail_with("Expected an undefined table")
    }),
  ]
}

fn failed_import(name, port, rows, cause) {
  it(name, fn() {
    // Act
    let result = read_failed_rows(port, rows)
    // Assert
    result
    |> should
    |> be_equal(Ok(#(cause, [])))
    |> or_fail_with("Expected atomic failure and a usable session")
  })
}

fn failure_tests() {
  [
    it("ignores an unrelated DOWN during a write", fn() {
      // Act
      let actual = read_stray_signal()
      // Assert
      actual |> should |> be_equal(Ok(2)) |> or_fail_with("Expected both rows")
    }),
    failure_test(
      "COPY on a stopped checkout",
      read_lost_copy,
      ConnectionProcessDown,
    ),
    failure_test("a chunk after CopyDone", read_closed_copy, CopyNotRunning),
    failure_test(
      "invalid SQL before a write",
      read_invalid_copy,
      RequestNotWritable(ZeroByteInString("query")),
    ),
    it("sends CopyFail on producer failure", fn() {
      // Act
      let actual = read_abandoned_input()
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(Error(EncodeFailed(1, "3000000000 is out of range for int4"))),
      )
      |> or_fail_with("Expected the exact field error and abandonment")
    }),
    it("preserves the server report on session termination", fn() {
      // Act
      let actual = read_fatal()
      // Assert
      actual
      |> should
      |> be_equal(Ok(Error(Server(shutdown_error()))))
      |> or_fail_with("Expected FATAL 57P01")
    }),
    it("refuses a query that ran instead of COPY", fn() {
      // Act
      let actual = read_statement()
      // Assert
      actual
      |> should
      |> be_equal(Ok(Error(CopyNotStarted(True))))
      |> or_fail_with("Expected a completed statement")
    }),
    it("refuses an export in place of an import", fn() {
      // Act
      let actual = read_reversed()
      // Assert
      actual
      |> should
      |> be_equal(Ok(Error(CopyNotStarted(True))))
      |> or_fail_with("Expected the completed export")
    }),
    it("rejects an import during an export", fn() {
      // Act
      let actual = read_refusal(False, True)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Error(CopyNotStarted(False))))
      |> or_fail_with("Expected a declined import")
    }),
  ]
}

fn interruption_tests() {
  [
    it(
      "expires a waiter and removes a cancelled stream when the writer exits",
      fn() {
        // Act
        let outcome = read_ended_import()
        // Assert
        outcome
        |> should
        |> be_equal(Ok(#(QueryTimeout(False), True)))
        |> or_fail_with("Expected a timed out waiter and the same backend")
      },
    ),
    failure_test(
      "keeps the final server report on a failed write",
      fn() { read_failed_write(False) },
      Server(shutdown_error()),
    ),
    failure_test(
      "reports TLS loss while writing a queued chunk",
      fn() { read_failed_write(True) },
      ConnectionLost(ClosedByServer),
    ),
    failure_test(
      "stopped during a write",
      fn() { read_interrupted(True, True) },
      ConnectionProcessDown,
    ),
    failure_test(
      "stopped while holding a row",
      fn() { read_interrupted(True, False) },
      ConnectionProcessDown,
    ),
    failure_test(
      "no reply while writing",
      fn() { read_interrupted(False, True) },
      QueryTimeout(False),
    ),
    failure_test(
      "no reply while holding a row",
      fn() { read_interrupted(False, False) },
      QueryTimeout(False),
    ),
    failure_test(
      "a slow fold reaches its deadline",
      read_slow_export,
      QueryTimeout(True),
    ),
    caller_test("abandons unsaved rows when the writer exits", True),
    caller_test("drains the stream when the reader exits", False),
  ]
}

fn caller_test(name, writing) {
  it(name, fn() {
    // Act
    let actual = read_ended_caller(writing)
    // Assert
    actual
    |> should
    |> be_equal(Ok(#(True, 0)))
    |> or_fail_with("Expected the same session with no unfinished writes")
  })
}

fn cancel_tests() {
  [
    failure_test("setup expires", read_copy_timeout, QueryTimeout(False)),
    failure_test("slow producer", read_chunk_timeout, QueryTimeout(False)),
    it("cancels a delayed import before writing", fn() {
      // Act
      let actual = read_input_cancel(True, True)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Error(QueryTimeout(True))))
      |> or_fail_with("Expected confirmed cancellation")
    }),
    it("delivers no rows after the export deadline", fn() {
      // Act
      let actual = read_output_cancel(False)
      // Assert
      actual
      |> should
      |> be_equal(Ok(#(Error(QueryTimeout(False)), [])))
      |> or_fail_with("Expected no late rows")
    }),
  ]
}

fn failure_test(name, run, reason) {
  it(name, fn() {
    // Act
    let result = run()
    // Assert
    result
    |> should
    |> be_equal(Ok(reason))
    |> or_fail_with("Expected the exact COPY failure")
  })
}

fn memory_test(name, importing, queue) {
  it(name, fn() {
    // Act
    let counted = read_memory(importing)
    // Assert
    counted
    |> should
    |> be_ok
    |> within_memory(memory_bound, queue)
    |> be_equal(1_000_000)
    |> or_fail_with("Expected one million rows and bounded memory")
  })
  |> set_stream_deadline
}

// The session deadline for one million rows is 60 seconds.
fn set_stream_deadline(node) {
  case node {
    Test(..) -> Test(..node, timeout_ms: Some(65_000))
    other -> other
  }
}
