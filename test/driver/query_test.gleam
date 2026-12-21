//// Tests for the steps of `dream_postgres/internal/driver/query/extended_query` and
//// `dream_postgres/internal/driver/query/simple_query`: each query step fed with the
//// messages of the flows of the PostgreSQL documentation ("Message Flow"),
//// one message at a time, with no server. Some flows come as bytes through
//// `decode_backend`.

import dream_postgres/internal/driver/message.{
  type BackendEvent, type Format, type ResultColumn, type ServerReport,
  BinaryFormat, Bind, BindComplete, Close, CloseComplete, CommandComplete,
  CopyBothResponse, CopyDataFromServer, CopyDoneFromServer, CopyInResponse,
  CopyOutResponse, DataRow, Describe, EmptyQueryResponse, ErrorResponse, Execute,
  Idle, InFailedTransaction, InTransaction, NoData, NoticeResponse,
  NotificationResponse, ParameterDescriptions, ParameterStatus, Parse,
  ParseComplete, Portal, PortalSuspended, Query, ReadyForQuery, Reply,
  ResultColumn, RowDescription, Statement, Sync, TextFormat,
}
import dream_postgres/internal/driver/query/extended_query.{
  handle_prepare_and_run, handle_prepare_step, handle_run, start_prepare,
  start_prepare_and_run, start_prepare_closing, start_run,
}
import dream_postgres/internal/driver/query/simple_query.{
  handle_simple_query, start_simple_query,
}
import dream_postgres/internal/driver/query/step.{
  type UnexpectedMessage, AwaitingBindComplete, AwaitingCloseComplete,
  AwaitingCopyComplete, AwaitingParameterDescription, AwaitingParseComplete,
  AwaitingPortalColumns, AwaitingReadyForQuery, AwaitingReadyForQueryAfterError,
  AwaitingStatementColumns, AwaitingStatementResult, ConnectionEnded,
  CopyNotSupported, Finished, Notice, Notification, Outcome, ParameterChanged,
  ReadingCopyOut, ReadingExecuteRows, ReadingSimpleQueryRows, ServerError,
  SimpleQueryFailure, StatementResult, UnexpectedMessage, create_failure_report,
}
import dream_postgres/raw.{
  type ColumnDescription, Binary, ColumnDescription, CommandResult, Null,
  ParameterDescription, StatementDescription, Text,
}
import dream_test/matchers.{
  be_equal, be_error, be_none, be_ok, be_some, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/server_report.{server_report}
import gleam/bit_array.{byte_size, concat}
import gleam/list.{map}
import gleam/option.{None, Some}
import matchers/be_wait.{be_wait}
import matchers/extract_backend_messages.{extract_backend_messages}
import matchers/extract_last_step.{extract_last_step}
import matchers/extract_query_feed.{extract_query_feed}
import matchers/extract_sent_messages.{extract_sent_messages}

// Row counts ----------------------------------------------------------------

type CountCase {
  CountCase(tag: String, count: Int)
}

/// The tests of the query steps.
pub fn tests() -> TestSuite {
  describe("dream_postgres/internal/driver/query", [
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

// The values of the tests ---------------------------------------------------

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

fn result_column(
  name: String,
  type_id: Int,
  number: Int,
  format: Format,
) -> ResultColumn(String) {
  ResultColumn(column: column(name, type_id, number), type_size: 4, format:)
}

fn unique_violation() -> ServerReport(String) {
  server_report(
    "ERROR",
    "23505",
    "duplicate key value violates unique constraint",
  )
}

fn copy_failed() -> ServerReport(String) {
  server_report(
    "ERROR",
    "57014",
    "COPY from stdin failed: COPY is not supported by this step",
  )
}

fn notice() -> ServerReport(String) {
  server_report("NOTICE", "00000", "table t does not exist, skipping")
}

// Prepare -------------------------------------------------------------------

fn prepare_tests() {
  [
    it("closes each stale statement before the Parse, in one round trip", fn() {
      // Act
      let start = start_prepare_closing(["s1", "s2"], "s3", "SELECT 1", [])

      // Assert
      start.messages
      |> should
      |> be_equal([
        Close(Statement("s1")),
        Close(Statement("s2")),
        Parse(statement: "s3", query: "SELECT 1", parameter_type_ids: []),
        Describe(Statement("s3")),
        Sync,
      ])
      |> or_fail_with("Expected two Close messages, then the prepare")
    }),
    it("reads each CloseComplete before the ParseComplete", fn() {
      // Arrange
      let start = start_prepare_closing(["s1", "s2"], "s3", "SELECT 1", [])
      let messages = [
        Reply(CloseComplete),
        Reply(CloseComplete),
        Reply(ParseComplete),
        Reply(ParameterDescriptions([])),
        Reply(NoData),
        Reply(ReadyForQuery(Idle)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_prepare_step)

      // Assert
      actual_value
      |> extract_last_step
      |> be_ok
      |> be_equal(
        Finished(
          Outcome(
            result: Ok(StatementDescription([], [])),
            status: Idle,
            asynchronous_messages: [],
          ),
        ),
      )
      |> or_fail_with("Expected the description after both CloseComplete")
    }),
    it("refuses a ParseComplete where a CloseComplete must come", fn() {
      // Arrange
      let start = start_prepare_closing(["s1"], "s2", "SELECT 1", [])

      // Act
      let step = handle_prepare_step(start.state, Reply(ParseComplete))

      // Assert
      step
      |> should
      |> be_error
      |> be_equal(UnexpectedMessage(ParseComplete, AwaitingCloseComplete, []))
      |> or_fail_with("Expected an unexpected message in AwaitingCloseComplete")
    }),
    it("sends Parse, Describe of the statement, and Sync", fn() {
      // Act
      let start = start_prepare("s1", "SELECT $1::int4", [23])

      // Assert
      start.messages
      |> should
      |> be_equal([
        Parse(statement: "s1", query: "SELECT $1::int4", parameter_type_ids: [
          23,
        ]),
        Describe(Statement("s1")),
        Sync,
      ])
      |> or_fail_with("Expected Parse, Describe(Statement) and Sync")
    }),
    it("waits after ParseComplete", fn() {
      // Arrange
      let start = start_prepare("s1", "SELECT 1", [])

      // Act
      let step = handle_prepare_step(start.state, Reply(ParseComplete))

      // Assert
      step
      |> should
      |> be_ok
      |> be_wait
      |> or_fail_with("Expected Wait after ParseComplete")
    }),
    it("describes each parameter and each column", fn() {
      // Arrange
      let start = start_prepare("s1", "SELECT id, name FROM users", [])
      let messages = [
        Reply(ParseComplete),
        Reply(
          ParameterDescriptions([
            ParameterDescription(23),
            ParameterDescription(25),
          ]),
        ),
        Reply(
          RowDescription([
            result_column("id", 23, 1, TextFormat),
            result_column("name", 25, 2, TextFormat),
          ]),
        ),
        Reply(ReadyForQuery(Idle)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_prepare_step)

      // Assert
      actual_value
      |> extract_last_step
      |> be_ok
      |> be_equal(
        Finished(
          Outcome(
            result: Ok(
              StatementDescription(
                parameters: [
                  ParameterDescription(23),
                  ParameterDescription(25),
                ],
                columns: [column("id", 23, 1), column("name", 25, 2)],
              ),
            ),
            status: Idle,
            asynchronous_messages: [],
          ),
        ),
      )
      |> or_fail_with("Expected the parameters and the columns")
    }),
    it("gives no columns for NoData", fn() {
      // Arrange
      let start = start_prepare("", "INSERT INTO t VALUES ($1)", [])
      let messages = [
        Reply(ParseComplete),
        Reply(ParameterDescriptions([ParameterDescription(23)])),
        Reply(NoData),
        Reply(ReadyForQuery(InTransaction)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_prepare_step)

      // Assert
      actual_value
      |> extract_last_step
      |> be_ok
      |> be_equal(
        Finished(
          Outcome(
            result: Ok(
              StatementDescription(
                parameters: [ParameterDescription(23)],
                columns: [],
              ),
            ),
            status: InTransaction,
            asynchronous_messages: [],
          ),
        ),
      )
      |> or_fail_with("Expected no columns and the status InTransaction")
    }),
    it("sends nothing more than the start messages", fn() {
      // Arrange
      let start = start_prepare("s1", "SELECT 1", [])
      let messages = [
        Reply(ParseComplete),
        Reply(ParameterDescriptions([])),
        Reply(NoData),
        Reply(ReadyForQuery(Idle)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_prepare_step)

      // Assert
      actual_value
      |> extract_sent_messages
      |> be_equal(<<>>)
      |> or_fail_with("Expected no messages to send")
    }),
  ]
}

// Run -----------------------------------------------------------------------

fn run_tests() {
  [
    it("sends Bind, Execute with no row limit, and Sync", fn() {
      // Act
      let start =
        start_run("s1", [Binary(<<0, 0, 0, 7>>), Text(<<"a">>), Null], [
          BinaryFormat,
        ])

      // Assert
      start.messages
      |> should
      |> be_equal([
        Bind(
          portal: "",
          statement: "s1",
          parameters: [Binary(<<0, 0, 0, 7>>), Text(<<"a">>), Null],
          result_formats: [BinaryFormat],
        ),
        Execute(portal: "", row_limit: 0),
        Sync,
      ])
      |> or_fail_with("Expected Bind, Execute and Sync")
    }),
    it("tags each cell with the format of its column", fn() {
      // Arrange
      let start = start_run("s1", [], [BinaryFormat, TextFormat])
      let messages = [
        Reply(BindComplete),
        Reply(DataRow([Some(<<0, 0, 0, 1>>), Some(<<"ada">>)])),
        Reply(DataRow([Some(<<0, 0, 0, 2>>), None])),
        Reply(CommandComplete("SELECT 2")),
        Reply(ReadyForQuery(Idle)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_run)

      // Assert
      actual_value
      |> extract_last_step
      |> be_ok
      |> be_equal(
        Finished(
          Outcome(
            result: Ok(CommandResult(
              rows: [
                [Binary(<<0, 0, 0, 1>>), Text(<<"ada">>)],
                [Binary(<<0, 0, 0, 2>>), Null],
              ],
              tag: "SELECT 2",
              count: 2,
            )),
            status: Idle,
            asynchronous_messages: [],
          ),
        ),
      )
      |> or_fail_with("Expected the rows in their formats and the count 2")
    }),
    it("gives text for each column when Bind gives no format", fn() {
      // Arrange
      let start = start_run("s1", [], [])
      let messages = [
        Reply(BindComplete),
        Reply(DataRow([Some(<<"1">>), Some(<<"ada">>)])),
        Reply(CommandComplete("SELECT 1")),
        Reply(ReadyForQuery(Idle)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_run)

      // Assert
      actual_value
      |> extract_last_step
      |> be_ok
      |> be_equal(
        Finished(
          Outcome(
            result: Ok(CommandResult(
              rows: [[Text(<<"1">>), Text(<<"ada">>)]],
              tag: "SELECT 1",
              count: 1,
            )),
            status: Idle,
            asynchronous_messages: [],
          ),
        ),
      )
      |> or_fail_with("Expected text cells")
    }),
    it("gives the one format of Bind to each column", fn() {
      // Arrange
      let start = start_run("s1", [], [BinaryFormat])
      let messages = [
        Reply(BindComplete),
        Reply(DataRow([Some(<<1>>), Some(<<2>>)])),
        Reply(CommandComplete("SELECT 1")),
        Reply(ReadyForQuery(Idle)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_run)

      // Assert
      actual_value
      |> extract_last_step
      |> be_ok
      |> be_equal(
        Finished(
          Outcome(
            result: Ok(CommandResult(
              rows: [[Binary(<<1>>), Binary(<<2>>)]],
              tag: "SELECT 1",
              count: 1,
            )),
            status: Idle,
            asynchronous_messages: [],
          ),
        ),
      )
      |> or_fail_with("Expected binary cells")
    }),
    it("gives no rows, the empty tag and 0 for an empty query", fn() {
      // Arrange
      let start = start_run("", [], [])
      let messages = [
        Reply(BindComplete),
        Reply(EmptyQueryResponse),
        Reply(ReadyForQuery(Idle)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_run)

      // Assert
      actual_value
      |> extract_last_step
      |> be_ok
      |> be_equal(
        Finished(
          Outcome(
            result: Ok(CommandResult(rows: [], tag: "", count: 0)),
            status: Idle,
            asynchronous_messages: [],
          ),
        ),
      )
      |> or_fail_with("Expected an empty command result")
    }),
  ]
}

// Prepare and run -------------------------------------------------------------

fn prepare_and_run_tests() {
  [
    it("sends Parse, Bind, Describe of the portal, Execute and Sync", fn() {
      // Act
      let start =
        start_prepare_and_run("SELECT $1::int4", [23], [Text(<<"5">>)], [
          BinaryFormat,
        ])

      // Assert
      start.messages
      |> should
      |> be_equal([
        Parse(statement: "", query: "SELECT $1::int4", parameter_type_ids: [23]),
        Bind(
          portal: "",
          statement: "",
          parameters: [Text(<<"5">>)],
          result_formats: [BinaryFormat],
        ),
        Describe(Portal("")),
        Execute(portal: "", row_limit: 0),
        Sync,
      ])
      |> or_fail_with("Expected the five messages of one round trip")
    }),
    it("gives the columns of the portal and the rows in their formats", fn() {
      // Arrange
      let start =
        start_prepare_and_run("SELECT id, name FROM users", [], [], [])
      let messages = [
        Reply(ParseComplete),
        Reply(BindComplete),
        Reply(
          RowDescription([
            result_column("id", 23, 1, BinaryFormat),
            result_column("name", 25, 2, TextFormat),
          ]),
        ),
        Reply(DataRow([Some(<<0, 0, 0, 1>>), Some(<<"ada">>)])),
        Reply(CommandComplete("SELECT 1")),
        Reply(ReadyForQuery(Idle)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_prepare_and_run)

      // Assert
      actual_value
      |> extract_last_step
      |> be_ok
      |> be_equal(
        Finished(
          Outcome(
            result: Ok(StatementResult(
              columns: [column("id", 23, 1), column("name", 25, 2)],
              result: CommandResult(
                rows: [[Binary(<<0, 0, 0, 1>>), Text(<<"ada">>)]],
                tag: "SELECT 1",
                count: 1,
              ),
            )),
            status: Idle,
            asynchronous_messages: [],
          ),
        ),
      )
      |> or_fail_with("Expected the columns and the tagged row")
    }),
    it("gives no columns for NoData", fn() {
      // Arrange
      let start = start_prepare_and_run("INSERT INTO t VALUES (1)", [], [], [])
      let messages = [
        Reply(ParseComplete),
        Reply(BindComplete),
        Reply(NoData),
        Reply(CommandComplete("INSERT 0 1")),
        Reply(ReadyForQuery(Idle)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_prepare_and_run)

      // Assert
      actual_value
      |> extract_last_step
      |> be_ok
      |> be_equal(
        Finished(
          Outcome(
            result: Ok(StatementResult(
              columns: [],
              result: CommandResult(rows: [], tag: "INSERT 0 1", count: 1),
            )),
            status: Idle,
            asynchronous_messages: [],
          ),
        ),
      )
      |> or_fail_with("Expected no columns and the count 1")
    }),
  ]
}

// Simple query --------------------------------------------------------------

fn simple_query_tests() {
  [
    it("sends one Query", fn() {
      // Act
      let start = start_simple_query("SELECT 1; SELECT 2")

      // Assert
      start.messages
      |> should
      |> be_equal([Query("SELECT 1; SELECT 2")])
      |> or_fail_with("Expected one Query")
    }),
    it("gives one result for each statement, in order", fn() {
      // Arrange
      let start =
        start_simple_query(
          "CREATE TABLE t (id int); INSERT INTO t VALUES (1), (2); SELECT id FROM t",
        )
      let messages = [
        Reply(CommandComplete("CREATE TABLE")),
        Reply(CommandComplete("INSERT 0 2")),
        Reply(RowDescription([result_column("id", 23, 1, TextFormat)])),
        Reply(DataRow([Some(<<"1">>)])),
        Reply(DataRow([Some(<<"2">>)])),
        Reply(CommandComplete("SELECT 2")),
        Reply(ReadyForQuery(Idle)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_simple_query)

      // Assert
      actual_value
      |> extract_last_step
      |> be_ok
      |> be_equal(
        Finished(
          Outcome(
            result: Ok([
              StatementResult(
                columns: [],
                result: CommandResult(rows: [], tag: "CREATE TABLE", count: 0),
              ),
              StatementResult(
                columns: [],
                result: CommandResult(rows: [], tag: "INSERT 0 2", count: 2),
              ),
              StatementResult(
                columns: [column("id", 23, 1)],
                result: CommandResult(
                  rows: [[Text(<<"1">>)], [Text(<<"2">>)]],
                  tag: "SELECT 2",
                  count: 2,
                ),
              ),
            ]),
            status: Idle,
            asynchronous_messages: [],
          ),
        ),
      )
      |> or_fail_with("Expected three results in order")
    }),
    it("gives no results for an empty simple query", fn() {
      // Arrange
      let start = start_simple_query("  ")
      let messages = [Reply(EmptyQueryResponse), Reply(ReadyForQuery(Idle))]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_simple_query)

      // Assert
      actual_value
      |> extract_last_step
      |> be_ok
      |> be_equal(
        Finished(
          Outcome(result: Ok([]), status: Idle, asynchronous_messages: []),
        ),
      )
      |> or_fail_with("Expected no results")
    }),
    it("tags the cells of a binary cursor as binary", fn() {
      // Arrange
      let start = start_simple_query("FETCH 1 FROM c")
      let messages = [
        Reply(RowDescription([result_column("id", 23, 1, BinaryFormat)])),
        Reply(DataRow([Some(<<0, 0, 0, 1>>)])),
        Reply(CommandComplete("FETCH 1")),
        Reply(ReadyForQuery(InTransaction)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_simple_query)

      // Assert
      actual_value
      |> extract_last_step
      |> be_ok
      |> be_equal(
        Finished(
          Outcome(
            result: Ok([
              StatementResult(
                columns: [column("id", 23, 1)],
                result: CommandResult(
                  rows: [[Binary(<<0, 0, 0, 1>>)]],
                  tag: "FETCH 1",
                  count: 1,
                ),
              ),
            ]),
            status: InTransaction,
            asynchronous_messages: [],
          ),
        ),
      )
      |> or_fail_with("Expected a binary cell")
    }),
    it("reads a simple query from the bytes of the server", fn() {
      // Arrange
      let start = start_simple_query("SELECT 1 AS n, NULL AS m")
      // The answer as the server sends it, with a ParameterStatus in the
      // middle.
      let bytes =
        concat([
          frame("T", <<
            2:16, "n", 0, 0:32, 0:16, 23:32, 4:16, -1:32, 0:16, "m", 0, 0:32,
            0:16, 25:32, -1:16, -1:32, 0:16,
          >>),
          frame("S", <<"application_name", 0, "dream", 0>>),
          frame("D", <<2:16, 1:32, "1", -1:32>>),
          frame("C", <<"SELECT 1", 0>>),
          frame("Z", <<"I">>),
        ])

      // Act
      let actual_value =
        bytes
        |> should
        |> extract_backend_messages

      // Assert
      actual_value
      |> extract_query_feed(start.state, handle_simple_query)
      |> extract_last_step
      |> be_ok
      |> be_equal(
        Finished(
          Outcome(
            result: Ok([
              StatementResult(
                columns: [
                  ColumnDescription("n", 23, -1, 0, 0),
                  ColumnDescription("m", 25, -1, 0, 0),
                ],
                result: CommandResult(
                  rows: [[Text(<<"1">>), Null]],
                  tag: "SELECT 1",
                  count: 1,
                ),
              ),
            ]),
            status: Idle,
            asynchronous_messages: [
              ParameterChanged("application_name", "dream"),
            ],
          ),
        ),
      )
      |> or_fail_with("Expected the result of the decoded messages")
    }),
  ]
}

fn frame(type_byte: String, body: BitArray) -> BitArray {
  <<type_byte:utf8, { byte_size(body) + 4 }:32, body:bits>>
}

// Server errors -------------------------------------------------------------

fn server_error_tests() {
  [
    it("reads to ReadyForQuery after an error in Parse", fn() {
      // Arrange
      let start = start_prepare("s1", "SELEC 1", [])
      let syntax_error =
        server_report("ERROR", "42601", "syntax error at or near")
      let messages = [
        Reply(ErrorResponse(syntax_error)),
        Reply(ReadyForQuery(InFailedTransaction)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_prepare_step)

      // Assert
      actual_value
      |> extract_last_step
      |> be_ok
      |> be_equal(
        Finished(
          Outcome(
            result: Error(syntax_error),
            status: InFailedTransaction,
            asynchronous_messages: [],
          ),
        ),
      )
      |> or_fail_with("Expected the error and the status")
    }),
    it("keeps an error of the Sync after the last answer", fn() {
      // Arrange
      let start = start_prepare("s1", "SELECT 1", [])
      let messages = [
        Reply(ParseComplete),
        Reply(ParameterDescriptions([])),
        Reply(NoData),
        Reply(ErrorResponse(unique_violation())),
        Reply(ReadyForQuery(Idle)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_prepare_step)

      // Assert
      actual_value
      |> extract_last_step
      |> be_ok
      |> be_equal(
        Finished(
          Outcome(
            result: Error(unique_violation()),
            status: Idle,
            asynchronous_messages: [],
          ),
        ),
      )
      |> or_fail_with("Expected the error of the Sync")
    }),
    it("reads to ReadyForQuery after an error in Execute", fn() {
      // Arrange
      let start = start_run("s1", [], [])
      let messages = [
        Reply(BindComplete),
        Reply(ErrorResponse(unique_violation())),
        Reply(ReadyForQuery(Idle)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_run)

      // Assert
      actual_value
      |> extract_last_step
      |> be_ok
      |> be_equal(
        Finished(
          Outcome(
            result: Error(ServerError(unique_violation())),
            status: Idle,
            asynchronous_messages: [],
          ),
        ),
      )
      |> or_fail_with("Expected the error of the Execute")
    }),
    it("gives the results before the error of a simple query", fn() {
      // Arrange
      let start =
        start_simple_query("BEGIN; INSERT INTO t VALUES (1); SELECT 1/0")
      let division = server_report("ERROR", "22012", "division by zero")
      let messages = [
        Reply(CommandComplete("BEGIN")),
        Reply(CommandComplete("INSERT 0 1")),
        Reply(RowDescription([result_column("?column?", 23, 0, TextFormat)])),
        Reply(ErrorResponse(division)),
        Reply(ReadyForQuery(InFailedTransaction)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_simple_query)

      // Assert
      actual_value
      |> extract_last_step
      |> be_ok
      |> be_equal(
        Finished(
          Outcome(
            result: Error(SimpleQueryFailure(
              completed: [
                StatementResult(
                  columns: [],
                  result: CommandResult(rows: [], tag: "BEGIN", count: 0),
                ),
                StatementResult(
                  columns: [],
                  result: CommandResult(rows: [], tag: "INSERT 0 1", count: 1),
                ),
              ],
              failure: ServerError(division),
            )),
            status: InFailedTransaction,
            asynchronous_messages: [],
          ),
        ),
      )
      |> or_fail_with("Expected two results and the error")
    }),
    it("ends the step at a FATAL error", fn() {
      // Arrange
      let start = start_run("s1", [], [])
      let shutdown =
        server_report(
          "FATAL",
          "57P01",
          "terminating connection due to administrator",
        )
      let messages = [
        Reply(BindComplete),
        NoticeResponse(notice()),
        Reply(ErrorResponse(shutdown)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_run)

      // Assert
      actual_value
      |> extract_last_step
      |> be_ok
      |> be_equal(ConnectionEnded(shutdown, [Notice(notice())]))
      |> or_fail_with("Expected the connection to end with the report")
    }),
    it("ends the step at a PANIC error, also after an error", fn() {
      // Arrange
      let start = start_simple_query("SELECT 1")
      let panic_report = server_report("PANIC", "XX000", "could not write")
      let messages = [
        Reply(ErrorResponse(unique_violation())),
        Reply(ErrorResponse(panic_report)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_simple_query)

      // Assert
      actual_value
      |> extract_last_step
      |> be_ok
      |> be_equal(ConnectionEnded(panic_report, []))
      |> or_fail_with("Expected the connection to end with the report")
    }),
    it("gives the report of a server error", fn() {
      // Act
      let found = create_failure_report(ServerError(unique_violation()))

      // Assert
      found
      |> should
      |> be_some
      |> be_equal(unique_violation())
      |> or_fail_with("Expected the report")
    }),
    it("gives no report for a COPY that ended without an error", fn() {
      // Act
      let found = create_failure_report(CopyNotSupported(None))

      // Assert
      found
      |> should
      |> be_none
      |> or_fail_with("Expected no report")
    }),
  ]
}

// COPY ----------------------------------------------------------------------

fn copy_tests() {
  [
    it("answers CopyInResponse with CopyFail and Sync in a run", fn() {
      // Arrange
      let start = start_run("s1", [], [])
      let messages = [
        Reply(BindComplete),
        Reply(CopyInResponse(TextFormat, [TextFormat])),
        Reply(ErrorResponse(copy_failed())),
        Reply(ReadyForQuery(Idle)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_run)

      // Assert
      actual_value
      |> extract_sent_messages
      |> be_equal(<<
        "f", 39:32, "COPY is not supported by this step":utf8, 0, "S", 4:32,
      >>)
      |> or_fail_with("Expected CopyFail and Sync")
    }),
    it("refuses a COPY FROM STDIN with the server's error", fn() {
      // Arrange
      let start = start_run("s1", [], [])
      let messages = [
        Reply(BindComplete),
        Reply(CopyInResponse(TextFormat, [TextFormat])),
        Reply(ErrorResponse(copy_failed())),
        Reply(ReadyForQuery(Idle)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_run)

      // Assert
      actual_value
      |> extract_last_step
      |> be_ok
      |> be_equal(
        Finished(
          Outcome(
            result: Error(CopyNotSupported(Some(copy_failed()))),
            status: Idle,
            asynchronous_messages: [],
          ),
        ),
      )
      |> or_fail_with("Expected CopyNotSupported with the error")
    }),
    it("reads a COPY TO STDOUT to its end and refuses it", fn() {
      // Arrange
      let start = start_prepare_and_run("COPY t TO STDOUT", [], [], [])
      let messages = [
        Reply(ParseComplete),
        Reply(BindComplete),
        Reply(NoData),
        Reply(CopyOutResponse(TextFormat, [TextFormat])),
        Reply(CopyDataFromServer(<<"1\n">>)),
        NoticeResponse(notice()),
        Reply(CopyDataFromServer(<<"2\n">>)),
        Reply(CopyDoneFromServer),
        Reply(CommandComplete("COPY 2")),
        Reply(ReadyForQuery(Idle)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_prepare_and_run)

      // Assert
      actual_value
      |> extract_last_step
      |> be_ok
      |> be_equal(
        Finished(
          Outcome(
            result: Error(CopyNotSupported(None)),
            status: Idle,
            asynchronous_messages: [Notice(notice())],
          ),
        ),
      )
      |> or_fail_with("Expected CopyNotSupported with no error")
    }),
    it("keeps an error during a COPY TO STDOUT", fn() {
      // Arrange
      let start = start_run("s1", [], [])
      let messages = [
        Reply(BindComplete),
        Reply(CopyOutResponse(TextFormat, [])),
        Reply(ErrorResponse(unique_violation())),
        Reply(ReadyForQuery(Idle)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_run)

      // Assert
      actual_value
      |> extract_last_step
      |> be_ok
      |> be_equal(
        Finished(
          Outcome(
            result: Error(CopyNotSupported(Some(unique_violation()))),
            status: Idle,
            asynchronous_messages: [],
          ),
        ),
      )
      |> or_fail_with("Expected CopyNotSupported with the error")
    }),
    it("answers CopyBothResponse with CopyDone and Sync in a run", fn() {
      // Arrange
      let start = start_run("s1", [], [])
      let messages = [
        Reply(BindComplete),
        Reply(CopyBothResponse(BinaryFormat, [])),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_run)

      // Assert
      actual_value
      |> extract_sent_messages
      |> be_equal(<<"c", 4:32, "S", 4:32>>)
      |> or_fail_with("Expected CopyDone and Sync")
    }),
    it("answers CopyInResponse with CopyFail only in a simple query", fn() {
      // Arrange
      let start = start_simple_query("COPY t FROM STDIN")
      let messages = [
        Reply(CopyInResponse(TextFormat, [TextFormat])),
        Reply(ErrorResponse(copy_failed())),
        Reply(ReadyForQuery(Idle)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_simple_query)

      // Assert
      actual_value
      |> extract_sent_messages
      |> be_equal(<<"f", 39:32, "COPY is not supported by this step":utf8, 0>>)
      |> or_fail_with("Expected CopyFail only")
    }),
    it("answers CopyBothResponse with CopyDone only in a simple query", fn() {
      // Arrange
      let start = start_simple_query("START_REPLICATION 0/0")
      let messages = [Reply(CopyBothResponse(BinaryFormat, []))]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_simple_query)

      // Assert
      actual_value
      |> extract_sent_messages
      |> be_equal(<<"c", 4:32>>)
      |> or_fail_with("Expected CopyDone only")
    }),
    it("goes on with the simple query after a COPY TO STDOUT", fn() {
      // Arrange
      let start = start_simple_query("COPY t TO STDOUT; SELECT 1")
      let messages = [
        Reply(CopyOutResponse(TextFormat, [TextFormat])),
        Reply(CopyDataFromServer(<<"1\n">>)),
        Reply(CopyDoneFromServer),
        Reply(CommandComplete("COPY 1")),
        Reply(RowDescription([result_column("?column?", 23, 0, TextFormat)])),
        Reply(DataRow([Some(<<"1">>)])),
        Reply(CommandComplete("SELECT 1")),
        Reply(ReadyForQuery(Idle)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_simple_query)

      // Assert
      actual_value
      |> extract_last_step
      |> be_ok
      |> be_equal(
        Finished(
          Outcome(
            result: Error(SimpleQueryFailure(
              completed: [
                StatementResult(
                  columns: [column("?column?", 23, 0)],
                  result: CommandResult(
                    rows: [[Text(<<"1">>)]],
                    tag: "SELECT 1",
                    count: 1,
                  ),
                ),
              ],
              failure: CopyNotSupported(None),
            )),
            status: Idle,
            asynchronous_messages: [],
          ),
        ),
      )
      |> or_fail_with("Expected the later result and CopyNotSupported")
    }),
  ]
}

// Asynchronous messages -----------------------------------------------------

fn asynchronous_tests() {
  [
    it("gives back each asynchronous message in order", fn() {
      // Arrange
      let start = start_prepare("s1", "SELECT 1", [])
      let messages = [
        Reply(ParameterStatus("TimeZone", "UTC")),
        Reply(ParseComplete),
        NoticeResponse(notice()),
        Reply(ParameterDescriptions([])),
        Reply(NotificationResponse(42, "jobs", "start")),
        Reply(NoData),
        Reply(ParameterStatus("is_superuser", "off")),
        Reply(ReadyForQuery(Idle)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_prepare_step)

      // Assert
      actual_value
      |> extract_last_step
      |> be_ok
      |> be_equal(
        Finished(
          Outcome(
            result: Ok(StatementDescription(parameters: [], columns: [])),
            status: Idle,
            asynchronous_messages: [
              ParameterChanged("TimeZone", "UTC"),
              Notice(notice()),
              Notification(42, "jobs", "start"),
              ParameterChanged("is_superuser", "off"),
            ],
          ),
        ),
      )
      |> or_fail_with("Expected the four asynchronous messages in order")
    }),
    it("gives back an asynchronous message after an error", fn() {
      // Arrange
      let start = start_run("s1", [], [])
      let messages = [
        Reply(ErrorResponse(unique_violation())),
        Reply(ParameterStatus("TimeZone", "UTC")),
        Reply(ReadyForQuery(Idle)),
      ]

      // Act
      let actual_value =
        messages
        |> should
        |> extract_query_feed(start.state, handle_run)

      // Assert
      actual_value
      |> extract_last_step
      |> be_ok
      |> be_equal(
        Finished(
          Outcome(
            result: Error(ServerError(unique_violation())),
            status: Idle,
            asynchronous_messages: [ParameterChanged("TimeZone", "UTC")],
          ),
        ),
      )
      |> or_fail_with("Expected the ParameterStatus with the error")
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
    // Arrange
    let start = start_run("s1", [], [])
    let messages = [
      Reply(BindComplete),
      Reply(CommandComplete(test_case.tag)),
      Reply(ReadyForQuery(Idle)),
    ]

    // Act
    let actual_value =
      messages
      |> should
      |> extract_query_feed(start.state, handle_run)

    // Assert
    actual_value
    |> extract_last_step
    |> be_ok
    |> be_equal(
      Finished(
        Outcome(
          result: Ok(CommandResult(
            rows: [],
            tag: test_case.tag,
            count: test_case.count,
          )),
          status: Idle,
          asynchronous_messages: [],
        ),
      ),
    )
    |> or_fail_with("Expected the count of " <> test_case.tag)
  })
}

// Unexpected messages -------------------------------------------------------

fn prepare_unexpected_test(
  name: String,
  messages: List(BackendEvent(String)),
  error: UnexpectedMessage(String),
) {
  it(name, fn() {
    // Arrange
    let start = start_prepare("s1", "SELECT 1", [])

    // Act
    let actual_value =
      messages
      |> should
      |> extract_query_feed(start.state, handle_prepare_step)

    // Assert
    actual_value
    |> extract_last_step
    |> be_error
    |> be_equal(error)
    |> or_fail_with("Expected the UnexpectedMessage of " <> name)
  })
}

fn run_unexpected_test(
  name: String,
  result_formats: List(Format),
  messages: List(BackendEvent(String)),
  error: UnexpectedMessage(String),
) {
  it(name, fn() {
    // Arrange
    let start = start_run("s1", [], result_formats)

    // Act
    let actual_value =
      messages
      |> should
      |> extract_query_feed(start.state, handle_run)

    // Assert
    actual_value
    |> extract_last_step
    |> be_error
    |> be_equal(error)
    |> or_fail_with("Expected the UnexpectedMessage of " <> name)
  })
}

fn prepare_and_run_unexpected_test(
  name: String,
  messages: List(BackendEvent(String)),
  error: UnexpectedMessage(String),
) {
  it(name, fn() {
    // Arrange
    let start = start_prepare_and_run("SELECT 1", [], [], [])

    // Act
    let actual_value =
      messages
      |> should
      |> extract_query_feed(start.state, handle_prepare_and_run)

    // Assert
    actual_value
    |> extract_last_step
    |> be_error
    |> be_equal(error)
    |> or_fail_with("Expected the UnexpectedMessage of " <> name)
  })
}

fn simple_query_unexpected_test(
  name: String,
  messages: List(BackendEvent(String)),
  error: UnexpectedMessage(String),
) {
  it(name, fn() {
    // Arrange
    let start = start_simple_query("SELECT 1")

    // Act
    let actual_value =
      messages
      |> should
      |> extract_query_feed(start.state, handle_simple_query)

    // Assert
    actual_value
    |> extract_last_step
    |> be_error
    |> be_equal(error)
    |> or_fail_with("Expected the UnexpectedMessage of " <> name)
  })
}

fn unexpected_tests() {
  [
    prepare_unexpected_test(
      "BindComplete before ParseComplete",
      [Reply(BindComplete)],
      UnexpectedMessage(BindComplete, AwaitingParseComplete, []),
    ),
    prepare_unexpected_test(
      "RowDescription before ParameterDescription",
      [Reply(ParseComplete), Reply(RowDescription([]))],
      UnexpectedMessage(RowDescription([]), AwaitingParameterDescription, []),
    ),
    prepare_unexpected_test(
      "DataRow in the description of a statement",
      [
        Reply(ParseComplete),
        Reply(ParameterDescriptions([])),
        Reply(DataRow([])),
      ],
      UnexpectedMessage(DataRow([]), AwaitingStatementColumns, []),
    ),
    prepare_unexpected_test(
      "ParseComplete after the last answer, with the asynchronous messages",
      [
        Reply(ParseComplete),
        Reply(ParameterDescriptions([])),
        Reply(NoData),
        Reply(ParameterStatus("TimeZone", "UTC")),
        Reply(ParseComplete),
      ],
      UnexpectedMessage(ParseComplete, AwaitingReadyForQuery, [
        ParameterChanged("TimeZone", "UTC"),
      ]),
    ),
    run_unexpected_test(
      "ParseComplete before BindComplete",
      [],
      [Reply(ParseComplete)],
      UnexpectedMessage(ParseComplete, AwaitingBindComplete, []),
    ),
    run_unexpected_test(
      "PortalSuspended with no row limit",
      [],
      [Reply(BindComplete), Reply(PortalSuspended)],
      UnexpectedMessage(PortalSuspended, ReadingExecuteRows, []),
    ),
    run_unexpected_test(
      "a DataRow with more values than the formats of Bind",
      [BinaryFormat, TextFormat],
      [
        Reply(BindComplete),
        Reply(DataRow([None, None, None])),
      ],
      UnexpectedMessage(DataRow([None, None, None]), ReadingExecuteRows, []),
    ),
    run_unexpected_test(
      "a tag whose count is not a number",
      [],
      [Reply(BindComplete), Reply(CommandComplete("SELECT x"))],
      UnexpectedMessage(CommandComplete("SELECT x"), ReadingExecuteRows, []),
    ),
    run_unexpected_test(
      "a counted tag with no count",
      [],
      [Reply(BindComplete), Reply(CommandComplete("SELECT"))],
      UnexpectedMessage(CommandComplete("SELECT"), ReadingExecuteRows, []),
    ),
    run_unexpected_test(
      "CloseComplete after an error",
      [],
      [Reply(ErrorResponse(unique_violation())), Reply(CloseComplete)],
      UnexpectedMessage(CloseComplete, AwaitingReadyForQueryAfterError, []),
    ),
    run_unexpected_test(
      "a second ErrorResponse",
      [],
      [
        Reply(ErrorResponse(unique_violation())),
        Reply(ErrorResponse(unique_violation())),
      ],
      UnexpectedMessage(
        ErrorResponse(unique_violation()),
        AwaitingReadyForQueryAfterError,
        [],
      ),
    ),
    run_unexpected_test(
      "DataRow in a COPY TO STDOUT",
      [],
      [
        Reply(BindComplete),
        Reply(CopyOutResponse(TextFormat, [])),
        Reply(DataRow([])),
      ],
      UnexpectedMessage(DataRow([]), ReadingCopyOut, []),
    ),
    run_unexpected_test(
      "DataRow at the end of a COPY",
      [],
      [
        Reply(BindComplete),
        Reply(CopyOutResponse(TextFormat, [])),
        Reply(CopyDoneFromServer),
        Reply(DataRow([])),
      ],
      UnexpectedMessage(DataRow([]), AwaitingCopyComplete, []),
    ),
    prepare_and_run_unexpected_test(
      "BindComplete in the description of a portal",
      [Reply(ParseComplete), Reply(BindComplete), Reply(BindComplete)],
      UnexpectedMessage(BindComplete, AwaitingPortalColumns, []),
    ),
    prepare_and_run_unexpected_test(
      "a DataRow with other values than the columns of the portal",
      [
        Reply(ParseComplete),
        Reply(BindComplete),
        Reply(NoData),
        Reply(DataRow([Some(<<"1">>)])),
      ],
      UnexpectedMessage(DataRow([Some(<<"1">>)]), ReadingExecuteRows, []),
    ),
    simple_query_unexpected_test(
      "DataRow before RowDescription in a simple query",
      [Reply(DataRow([]))],
      UnexpectedMessage(DataRow([]), AwaitingStatementResult, []),
    ),
    simple_query_unexpected_test(
      "ReadyForQuery inside the rows of a simple query",
      [Reply(RowDescription([])), Reply(ReadyForQuery(Idle))],
      UnexpectedMessage(ReadyForQuery(Idle), ReadingSimpleQueryRows, []),
    ),
    simple_query_unexpected_test(
      "a DataRow with more values than the columns of a simple query",
      [
        Reply(RowDescription([result_column("n", 23, 1, TextFormat)])),
        Reply(DataRow([None, None])),
      ],
      UnexpectedMessage(DataRow([None, None]), ReadingSimpleQueryRows, []),
    ),
    simple_query_unexpected_test(
      "a tag whose count is not a number in a simple query",
      [Reply(CommandComplete("INSERT 0 many"))],
      UnexpectedMessage(
        CommandComplete("INSERT 0 many"),
        AwaitingStatementResult,
        [],
      ),
    ),
  ]
}
