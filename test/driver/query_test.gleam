//// Query results and phase errors at the public application boundary.
//// A loopback PostgreSQL peer checks frontend frames before replying.

import dream_postgres/error.{
  AwaitingBindComplete, AwaitingCloseComplete, AwaitingCopyComplete,
  AwaitingParameterDescription, AwaitingParseComplete, AwaitingPortalColumns,
  AwaitingReadyForQuery, AwaitingReadyForQueryAfterError,
  AwaitingStatementColumns, AwaitingStatementResult, BindComplete, CloseComplete,
  CommandComplete, CopyStatementRefused, DataRow, ErrorResponse, ErrorSeverity,
  PanicSeverity, ParseComplete, PortalSuspended, ProtocolViolation,
  ReadingCopyOut, ReadingExecuteRows, ReadingSqlRows, ReadyForQuery,
  RowDescription, Server, ServerError, SqlStatementFailed,
  UnexpectedServerMessage,
}
import dream_postgres/raw.{
  type ColumnDescription, Binary, ColumnDescription, CommandResult, Null,
  ParameterDescription, StatementDescription, Text,
}
import dream_postgres/sql_state.{InternalError, SyntaxError, UniqueViolation}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/protocol_peer.{
  close_failure, execute_failure, frame, portal_failure, prepare_failure,
  sql_failure,
}
import fixtures/query_failures.{
  division_reply, panic_reply, read_after_output, read_output, read_rejection,
  read_report, read_shutdown,
}
import fixtures/query_frames.{
  column_header, command, read_description, read_empty, read_eviction,
  read_excess_cells, read_messages, read_mixed_parameters, read_named_prepare,
  read_no_data, read_pairs, read_paused, read_repeated_format, read_simple,
  read_stale_statements, read_tag, read_text_rows, read_unnamed,
  read_unnamed_command, unique_failure,
}
import fixtures/reported_errors.{division_error, shutdown_error}
import fixtures/statement_outcomes.{read_failed_reprepare}
import gleam/list.{map}
import gleam/option.{None, Some}

const ready = <<"Z", 5:32, "I">>

const notice = "table t does not exist, skipping"

type CountCase {
  CountCase(tag: String, count: Int)
}

/// The tests of the query steps.
pub fn tests() -> TestSuite {
  describe("the public query protocols", [
    group("prepare", prepare_tests()),
    group("run a prepared statement", run_tests()),
    group("prepare and run in one round trip", prepare_and_run_tests()),
    group("simple query", simple_query_tests()),
    group("server errors", server_error_tests()),
    group("COPY", copy_tests()),
    group("asynchronous messages", asynchronous_tests()),
    group("the row count of a command tag", map(count_cases(), count_test)),
    group("messages that a phase does not allow", unexpected_tests()),
  ])
}

fn column(
  name: String,
  type_id: Int,
  number: Int,
) -> ColumnDescription(String) {
  ColumnDescription(
    name:,
    type_id:,
    type_modifier: -1,
    table_id: 16_384,
    column_number: number,
  )
}

fn unique_violation() {
  ServerError(
    ..shutdown_error(),
    severity: ErrorSeverity,
    localized_severity: "ERROR",
    sql_state: UniqueViolation,
    message: "duplicate key value violates unique constraint",
  )
}

fn pair_result() {
  CommandResult(
    [[Binary(<<1:32>>), Text(<<"ada">>)], [Binary(<<2:32>>), Null]],
    "SELECT 2",
    2,
  )
}

fn pair_description() {
  StatementDescription([ParameterDescription(23), ParameterDescription(25)], [
    column("id", 23, 1),
    column("name", 25, 2),
  ])
}

fn mixed_description() {
  StatementDescription(
    [
      ParameterDescription(23),
      ParameterDescription(25),
      ParameterDescription(23),
    ],
    [],
  )
}

fn deletion() {
  CommandResult([], "DELETE 1", 1)
}

fn syntax_failure() {
  frame(69, <<
    "SERROR",
    0,
    "VERROR",
    0,
    "C42601",
    0,
    "Msyntax error at or near",
    0,
    0,
  >>)
}

fn syntax_error() {
  ServerError(
    ..shutdown_error(),
    severity: ErrorSeverity,
    localized_severity: "ERROR",
    sql_state: SyntaxError,
    message: "syntax error at or near",
  )
}

fn panic_error() {
  ServerError(
    ..shutdown_error(),
    severity: PanicSeverity,
    localized_severity: "PANIC",
    sql_state: InternalError,
    message: "could not write",
  )
}

fn batch() {
  <<
    { command("CREATE TABLE") }:bits,
    { command("INSERT 0 2") }:bits,
    { column_header("id", 0) }:bits,
    "D",
    11:32,
    1:16,
    1:32,
    "1",
    "D",
    11:32,
    1:16,
    1:32,
    "2",
    { command("SELECT 2") }:bits,
    ready:bits,
  >>
}

fn batch_results() {
  [
    CommandResult([], "CREATE TABLE", 0),
    CommandResult([], "INSERT 0 2", 2),
    CommandResult([[Text(<<"1">>)], [Text(<<"2">>)]], "SELECT 2", 2),
  ]
}

fn mixed_row() {
  <<
    {
      frame(84, <<
        2:16,
        "n",
        0,
        0:32,
        0:16,
        23:32,
        4:16,
        -1:32,
        0:16,
        "m",
        0,
        0:32,
        0:16,
        25:32,
        -1:16,
        -1:32,
        0:16,
      >>)
    }:bits,
    { frame(83, <<"application_name", 0, "dream", 0>>) }:bits,
    "D",
    15:32,
    2:16,
    1:32,
    "1",
    -1:32,
    { command("SELECT 1") }:bits,
    ready:bits,
  >>
}

fn prepare_tests() {
  [
    it("closes both stale statements before the Parse in one round trip", fn() {
      // Act
      let actual = read_stale_statements()
      // Assert
      actual
      |> should
      |> be_equal(Ok(1))
      |> or_fail_with(
        "Expected that the client closes both stale statements before the Parse in one round trip",
      )
    }),
    it("consumes CloseComplete before the next ParseComplete", fn() {
      // Act
      let actual = read_eviction()
      // Assert
      actual
      |> should
      |> be_equal(Ok(1))
      |> or_fail_with(
        "Expected that the client consumes CloseComplete before the next ParseComplete",
      )
    }),
    it("refuses ParseComplete where CloseComplete is required", fn() {
      // Act
      let actual = close_failure(<<"1", 4:32>>)
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(UnexpectedServerMessage(ParseComplete, AwaitingCloseComplete)),
      )
      |> or_fail_with(
        "Expected that the client refuses ParseComplete where CloseComplete is required",
      )
    }),
    it("sends the named Parse, Describe and Sync", fn() {
      // Act
      let actual = read_named_prepare()
      // Assert
      actual
      |> should
      |> be_equal(Ok(StatementDescription([ParameterDescription(23)], [])))
      |> or_fail_with(
        "Expected that the client sends the named Parse, Describe and Sync",
      )
    }),
    it("waits after ParseComplete", fn() {
      // Act
      let actual = read_paused(True)
      // Assert
      actual
      |> should
      |> be_equal(Ok(#(deletion(), 1)))
      |> or_fail_with("Expected that the client waits after ParseComplete")
    }),
    it("describes every parameter and column", fn() {
      // Act
      let actual = read_description()
      // Assert
      actual
      |> should
      |> be_equal(Ok(pair_description()))
      |> or_fail_with(
        "Expected that the client describes every parameter and column",
      )
    }),
    it("gives no columns for NoData", fn() {
      // Act
      let actual = read_no_data()
      // Assert
      actual
      |> should
      |> be_equal(Ok(StatementDescription([], [])))
      |> or_fail_with("Expected that the client gives no columns for NoData")
    }),
    it(
      "sends nothing between ParseComplete and the rest of the description",
      fn() {
        // Act
        let actual = read_paused(False)
        // Assert
        actual
        |> should
        |> be_equal(Ok(#(deletion(), 1)))
        |> or_fail_with(
          "Expected that the client sends nothing between ParseComplete and the rest of the description",
        )
      },
    ),
  ]
}

fn run_tests() {
  [
    it("sends a mixed Bind, Execute without a row limit and Sync", fn() {
      // Act
      let actual = read_mixed_parameters()
      // Assert
      actual
      |> should
      |> be_equal(Ok(#(#(mixed_description(), deletion()), 1)))
      |> or_fail_with(
        "Expected that the client sends a mixed Bind, Execute without a row limit and Sync",
      )
    }),
    it("tags each cell with its requested format", fn() {
      // Act
      let actual = read_pairs(True)
      // Assert
      actual
      |> should
      |> be_equal(Ok(#(pair_result(), [#(1, Some("ada")), #(2, None)])))
      |> or_fail_with(
        "Expected that the client tags each cell with its requested format",
      )
    }),
    it("gives text for each column of a command", fn() {
      // Act
      let actual = read_text_rows()
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(#(
          CommandResult([[Text(<<"1">>), Text(<<"ada">>)]], "SELECT 1", 1),
          1,
        )),
      )
      |> or_fail_with(
        "Expected that the client gives text for each column of a command",
      )
    }),
    it("tags both cells as binary before rejecting the wrong row width", fn() {
      // Act
      let actual = read_repeated_format()
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(#(
          CommandResult([[Binary(<<1:32>>), Binary(<<2:32>>)]], "SELECT 1", 1),
          Error(ProtocolViolation(
            "a row has 2 values, and the result has 1 columns",
          )),
        )),
      )
      |> or_fail_with(
        "Expected that the client tags both cells as binary before rejecting the wrong row width",
      )
    }),
    it("gives no rows, the empty tag and zero for an empty query", fn() {
      // Act
      let actual = read_empty()
      // Assert
      actual
      |> should
      |> be_equal(Ok(#(CommandResult([], "", 0), 0)))
      |> or_fail_with(
        "Expected that the client gives no rows, the empty tag and zero for an empty query",
      )
    }),
  ]
}

fn prepare_and_run_tests() {
  [
    it("sends Parse, Bind, Describe of the portal, Execute and Sync", fn() {
      // Act
      let actual = read_unnamed()
      // Assert
      actual
      |> should
      |> be_equal(Ok([5]))
      |> or_fail_with(
        "Expected that the client sends Parse, Bind, Describe of the portal, Execute and Sync",
      )
    }),
    it("gives the portal rows in their formats", fn() {
      // Act
      let actual = read_pairs(False)
      // Assert
      actual
      |> should
      |> be_equal(Ok(#(pair_result(), [#(1, Some("ada")), #(2, None)])))
      |> or_fail_with(
        "Expected that the client gives the portal rows in their formats",
      )
    }),
    it("gives no columns for NoData", fn() {
      // Act
      let actual = read_unnamed_command()
      // Assert
      actual
      |> should
      |> be_equal(Ok(1))
      |> or_fail_with("Expected that the client gives no columns for NoData")
    }),
  ]
}

fn simple_query_tests() {
  [
    it("sends one Query for both statements", fn() {
      // Act
      let actual =
        read_simple("SELECT 1; SELECT 2", <<
          { command("SELECT 1") }:bits,
          { command("SELECT 1") }:bits,
          ready:bits,
        >>)
      // Assert
      actual
      |> should
      |> be_equal(
        Ok([CommandResult([], "SELECT 1", 1), CommandResult([], "SELECT 1", 1)]),
      )
      |> or_fail_with(
        "Expected that the client sends one Query for both statements",
      )
    }),
    it("gives the individual results in order", fn() {
      // Act
      let actual =
        read_simple(
          "CREATE TABLE t (id int); INSERT INTO t VALUES (1), (2); SELECT id FROM t",
          batch(),
        )
      // Assert
      actual
      |> should
      |> be_equal(Ok(batch_results()))
      |> or_fail_with(
        "Expected that the client gives the individual results in order",
      )
    }),
    it("gives no results for an empty query", fn() {
      // Act
      let actual = read_simple("", <<"I", 4:32, ready:bits>>)
      // Assert
      actual
      |> should
      |> be_equal(Ok([]))
      |> or_fail_with(
        "Expected that the client gives no results for an empty query",
      )
    }),
    it("tags cells of a binary cursor as binary", fn() {
      // Act
      let actual =
        read_simple("FETCH FROM c", <<
          { column_header("id", 1) }:bits,
          "D",
          14:32,
          1:16,
          4:32,
          1:32,
          { command("FETCH 1") }:bits,
          "Z",
          5:32,
          "T",
        >>)
      // Assert
      actual
      |> should
      |> be_equal(Ok([CommandResult([[Binary(<<1:32>>)]], "FETCH 1", 1)]))
      |> or_fail_with(
        "Expected that the client tags cells of a binary cursor as binary",
      )
    }),
    it("preserves cells across ParameterStatus", fn() {
      // Act
      let actual = read_simple("SELECT 1 AS n, NULL AS m", mixed_row())
      // Assert
      actual
      |> should
      |> be_equal(Ok([CommandResult([[Text(<<"1">>), Null]], "SELECT 1", 1)]))
      |> or_fail_with(
        "Expected that the client preserves cells across ParameterStatus",
      )
    }),
  ]
}

fn server_error_tests() {
  [
    it("reports a failed re-prepare after the cached plan changes", fn() {
      // Act
      let actual =
        read_failed_reprepare(<<{ syntax_failure() }:bits, ready:bits>>)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Server(syntax_error())))
      |> or_fail_with(
        "Expected the second Parse failure after stale-plan recovery",
      )
    }),
    it("reads through ReadyForQuery after a Parse error", fn() {
      // Act
      let actual =
        prepare_failure(<<{ syntax_failure() }:bits, "Z", 5:32, "E">>)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Server(syntax_error())))
      |> or_fail_with(
        "Expected that the client reads through ReadyForQuery after a Parse error",
      )
    }),
    it("keeps a Sync error after the last answer", fn() {
      // Act
      let actual =
        prepare_failure(<<
          "1",
          4:32,
          "t",
          6:32,
          0:16,
          "n",
          4:32,
          { unique_failure() }:bits,
          ready:bits,
        >>)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Server(unique_violation())))
      |> or_fail_with(
        "Expected that the client keeps a Sync error after the last answer",
      )
    }),
    it("reads through ReadyForQuery after an Execute error", fn() {
      // Act
      let actual =
        execute_failure(<<"2", 4:32, { unique_failure() }:bits, ready:bits>>)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Server(unique_violation())))
      |> or_fail_with(
        "Expected that the client reads through ReadyForQuery after an Execute error",
      )
    }),
    it("counts both commands completed before division failed", fn() {
      // Act
      let actual = sql_failure(division_reply())
      // Assert
      actual
      |> should
      |> be_equal(Ok(SqlStatementFailed(2, division_error())))
      |> or_fail_with(
        "Expected that the client counts both commands completed before division failed",
      )
    }),
    it("ends a statement at FATAL and preserves the preceding notice", fn() {
      // Act
      let actual = read_shutdown()
      // Assert
      actual
      |> should
      |> be_equal(Ok(#(notice, Server(shutdown_error()))))
      |> or_fail_with(
        "Expected that the client ends a statement at FATAL and preserves the preceding notice",
      )
    }),
    it("ends immediately on PANIC even after a prior error", fn() {
      // Act
      let actual = sql_failure(panic_reply())
      // Assert
      actual
      |> should
      |> be_equal(Ok(Server(panic_error())))
      |> or_fail_with(
        "Expected that the client ends immediately on PANIC even after a prior error",
      )
    }),
    it("gives the report of a server error", fn() {
      // Act
      let actual = read_report(False)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Some(unique_violation())))
      |> or_fail_with(
        "Expected that the client gives the report of a server error",
      )
    }),
    it("gives no report for COPY ending without an error", fn() {
      // Act
      let actual = read_report(True)
      // Assert
      actual
      |> should
      |> be_equal(Ok(None))
      |> or_fail_with(
        "Expected that the client gives no report for COPY ending without an error",
      )
    }),
  ]
}

fn copy_tests() {
  [
    it("answers CopyInResponse with CopyFail and Sync", fn() {
      // Act
      let actual = read_rejection(False, False, False)
      // Assert
      actual
      |> should
      |> be_equal(Ok(CopyStatementRefused(0)))
      |> or_fail_with(
        "Expected that the client answers CopyInResponse with CopyFail and Sync",
      )
    }),
    it("refuses COPY FROM STDIN and drains the server error", fn() {
      // Act
      let actual = read_rejection(False, False, True)
      // Assert
      actual
      |> should
      |> be_equal(Ok(CopyStatementRefused(0)))
      |> or_fail_with(
        "Expected that the client refuses COPY FROM STDIN and drains the server error",
      )
    }),
    it("reads COPY TO STDOUT to its end and refuses it", fn() {
      // Act
      let actual = read_output(False)
      // Assert
      actual
      |> should
      |> be_equal(Ok(CopyStatementRefused(0)))
      |> or_fail_with(
        "Expected that the client reads COPY TO STDOUT to its end and refuses it",
      )
    }),
    it("handles an error while refusing COPY TO STDOUT", fn() {
      // Act
      let actual = read_output(True)
      // Assert
      actual
      |> should
      |> be_equal(Ok(CopyStatementRefused(0)))
      |> or_fail_with(
        "Expected that the client handles an error while refusing COPY TO STDOUT",
      )
    }),
    it("answers CopyBothResponse with CopyDone and Sync", fn() {
      // Act
      let actual = read_rejection(False, True, False)
      // Assert
      actual
      |> should
      |> be_equal(Ok(CopyStatementRefused(0)))
      |> or_fail_with(
        "Expected that the client answers CopyBothResponse with CopyDone and Sync",
      )
    }),
    it("answers CopyInResponse with CopyFail alone for simple SQL", fn() {
      // Act
      let actual = read_rejection(True, False, True)
      // Assert
      actual
      |> should
      |> be_equal(Ok(CopyStatementRefused(0)))
      |> or_fail_with(
        "Expected that the client answers CopyInResponse with CopyFail alone for simple SQL",
      )
    }),
    it("answers CopyBothResponse with CopyDone alone for simple SQL", fn() {
      // Act
      let actual = read_rejection(True, True, False)
      // Assert
      actual
      |> should
      |> be_equal(Ok(CopyStatementRefused(0)))
      |> or_fail_with(
        "Expected that the client answers CopyBothResponse with CopyDone alone for simple SQL",
      )
    }),
    it("continues the simple query after a COPY TO STDOUT", fn() {
      // Act
      let actual = read_after_output()
      // Assert
      actual
      |> should
      |> be_equal(Ok(CopyStatementRefused(1)))
      |> or_fail_with(
        "Expected that the client continues the simple query after a COPY TO STDOUT",
      )
    }),
  ]
}

fn asynchronous_tests() {
  [
    it(
      "delivers a notice among parameter changes and notification messages",
      fn() {
        // Act
        let actual = read_messages(False)
        // Assert
        actual
        |> should
        |> be_equal(Ok(#(notice, Ok(1))))
        |> or_fail_with(
          "Expected that the client delivers a notice among parameter changes and notification messages",
        )
      },
    ),
    it("handles changes and notices after a server error", fn() {
      // Act
      let actual = read_messages(True)
      // Assert
      actual
      |> should
      |> be_equal(Ok(#(notice, Error(Server(unique_violation())))))
      |> or_fail_with(
        "Expected that the client handles changes and notices after a server error",
      )
    }),
  ]
}

fn count_cases() -> List(CountCase) {
  [
    CountCase("INSERT 0 3", 3),
    CountCase("UPDATE 2", 2),
    CountCase("DELETE 1", 1),
    CountCase("MERGE 4", 4),
    CountCase("SELECT 5", 5),
    CountCase("MOVE 6", 6),
    CountCase("FETCH 7", 7),
    CountCase("COPY 8", 8),
    CountCase("CREATE TABLE", 0),
    CountCase("BEGIN", 0),
    CountCase("", 0),
  ]
}

fn count_test(test_case: CountCase) {
  it("gives " <> test_case.tag <> " the count of its tag", fn() {
    // Act
    let actual = read_tag(test_case.tag)
    // Assert
    actual
    |> should
    |> be_equal(
      Ok(#(CommandResult([], test_case.tag, test_case.count), test_case.count)),
    )
    |> or_fail_with("Expected the row count for " <> test_case.tag)
  })
}

fn unexpected_tests() {
  [
    unexpected_test(
      "BindComplete before ParseComplete",
      prepare_failure,
      <<"2", 4:32>>,
      BindComplete,
      AwaitingParseComplete,
    ),
    unexpected_test(
      "RowDescription before ParameterDescription",
      prepare_failure,
      <<"1", 4:32, "T", 6:32, 0:16>>,
      RowDescription,
      AwaitingParameterDescription,
    ),
    unexpected_test(
      "DataRow in the description of a statement",
      prepare_failure,
      <<"1", 4:32, "t", 6:32, 0:16, "D", 6:32, 0:16>>,
      DataRow,
      AwaitingStatementColumns,
    ),
    unexpected_test(
      "ParseComplete after the last answer, with the asynchronous messages",
      prepare_failure,
      <<
        "1",
        4:32,
        "t",
        6:32,
        0:16,
        "n",
        4:32,
        { frame(83, <<"TimeZone", 0, "UTC", 0>>) }:bits,
        "1",
        4:32,
      >>,
      ParseComplete,
      AwaitingReadyForQuery,
    ),
    unexpected_test(
      "ParseComplete before BindComplete",
      execute_failure,
      <<"1", 4:32>>,
      ParseComplete,
      AwaitingBindComplete,
    ),
    unexpected_test(
      "PortalSuspended with no row limit",
      execute_failure,
      <<"2", 4:32, "s", 4:32>>,
      PortalSuspended,
      ReadingExecuteRows,
    ),
    unexpected_test(
      "a DataRow with more values than the formats of Bind",
      read_excess_cells,
      <<"2", 4:32, "D", 18:32, 3:16, -1:32, -1:32, -1:32>>,
      DataRow,
      ReadingExecuteRows,
    ),
    unexpected_test(
      "a tag whose count is not a number",
      execute_failure,
      <<"2", 4:32, "C", 13:32, "SELECT x", 0>>,
      CommandComplete,
      ReadingExecuteRows,
    ),
    unexpected_test(
      "a counted tag with no count",
      execute_failure,
      <<"2", 4:32, "C", 11:32, "SELECT", 0>>,
      CommandComplete,
      ReadingExecuteRows,
    ),
    unexpected_test(
      "CloseComplete after an error",
      execute_failure,
      <<{ unique_failure() }:bits, "3", 4:32>>,
      CloseComplete,
      AwaitingReadyForQueryAfterError,
    ),
    unexpected_test(
      "a second ErrorResponse",
      execute_failure,
      <<{ unique_failure() }:bits, { unique_failure() }:bits>>,
      ErrorResponse,
      AwaitingReadyForQueryAfterError,
    ),
    unexpected_test(
      "DataRow in a COPY TO STDOUT",
      execute_failure,
      <<"2", 4:32, "H", 7:32, 0, 0:16, "D", 6:32, 0:16>>,
      DataRow,
      ReadingCopyOut,
    ),
    unexpected_test(
      "DataRow at the end of a COPY",
      execute_failure,
      <<"2", 4:32, "H", 7:32, 0, 0:16, "c", 4:32, "D", 6:32, 0:16>>,
      DataRow,
      AwaitingCopyComplete,
    ),
    unexpected_test(
      "BindComplete in the description of a portal",
      portal_failure,
      <<"1", 4:32, "2", 4:32, "2", 4:32>>,
      BindComplete,
      AwaitingPortalColumns,
    ),
    unexpected_test(
      "a DataRow with other values than the columns of the portal",
      portal_failure,
      <<"1", 4:32, "2", 4:32, "n", 4:32, "D", 11:32, 1:16, 1:32, "1">>,
      DataRow,
      ReadingExecuteRows,
    ),
    unexpected_test(
      "DataRow before RowDescription in a simple query",
      sql_failure,
      <<"D", 6:32, 0:16>>,
      DataRow,
      AwaitingStatementResult,
    ),
    unexpected_test(
      "ReadyForQuery inside the rows of a simple query",
      sql_failure,
      <<"T", 6:32, 0:16, "Z", 5:32, "I">>,
      ReadyForQuery,
      ReadingSqlRows,
    ),
    unexpected_test(
      "a DataRow with more values than the columns of a simple query",
      sql_failure,
      <<{ column_header("n", 0) }:bits, "D", 14:32, 2:16, -1:32, -1:32>>,
      DataRow,
      ReadingSqlRows,
    ),
    unexpected_test(
      "a tag whose count is not a number in a simple query",
      sql_failure,
      <<"C", 18:32, "INSERT 0 many", 0>>,
      CommandComplete,
      AwaitingStatementResult,
    ),
  ]
}

fn unexpected_test(name, read, response, message, phase) {
  it(name, fn() {
    // Act
    let actual = read(response)
    // Assert
    actual
    |> should
    |> be_equal(Ok(UnexpectedServerMessage(message, phase)))
    |> or_fail_with("Expected the exact protocol phase for " <> name)
  })
}
