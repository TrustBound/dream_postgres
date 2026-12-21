//// Tests for COPY in `dream_postgres/internal/driver/connection`: `copy_from` and
//// `copy_to` on the driver servers of PostgreSQL 16 to 19. The produce
//// functions, folds and COPY setup hooks are in `fixtures/copy_callbacks`.
////
//// Each describe has one kind of setup: a connection for each test, a
//// connection with a control connection for each test, a proxied
//// connection for each test, or one act that several tests check. The
//// setups and teardowns start and stop every connection, proxy and
//// caller.

import dream_postgres/error.{ZeroByteInString}
import dream_postgres/internal/driver/connection/call.{type Connection}
import dream_postgres/internal/driver/connection/copy_caller.{
  copy_from, copy_to, run_chunk_write,
}
import dream_postgres/internal/driver/connection/event.{
  ConnectionLost, ServerStoppedReading, SocketFailed,
}
import dream_postgres/internal/driver/connection/outcome.{type Outcome, Outcome}
import dream_postgres/internal/driver/connection/request_failure.{
  type ChunkError, type ConnectionStateError, type CopyError,
  type SimpleQueryError, AppFailed, ChunkCopyNotRunning, ChunkFailed,
  ConnectionEnded, ConnectionProcessDown, CopyFailed, CopyNotStarted,
  CopyUnencodable, DeadlinePassed, SimpleQueryRequestFailed,
}
import dream_postgres/internal/driver/connection/simple_query.{run_simple_query}
import dream_postgres/internal/driver/connection/statement.{statement}
import dream_postgres/internal/driver/connection/status.{get_transaction_status}
import dream_postgres/internal/driver/deadline.{Unbounded, Within}
import dream_postgres/internal/driver/message.{
  type TransactionStatus, Idle, InFailedTransaction, InTransaction,
}

import dream_postgres/internal/driver/transport.{SocketClosed}
import dream_postgres/raw.{CommandResult, Text}
import dream_test/context.{type Context}
import dream_test/matchers.{be_equal, be_error, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit_context.{
  type ContextNode, after_each, before_each, describe, group, it,
}
import driver/proxy.{answer_next_request, inject, reset_client}
import driver/server_connection.{
  type ActOutcome, type ControlledConnection, type ProxiedConnection, act_setup,
  caller_answer, connection_act_setup, connection_setup, controlled_act_setup,
  controlled_setup, fatal_error_bytes, pid_of, proxied_setup, resume_connection,
  run_control_simple_query, run_controlled_setup_simple_query,
  run_proxied_setup_simple_query, run_setup_simple_query, send_stray_down,
  short_wait_act_setup, start_caller, start_connection, start_test_connection,
  start_test_controlled, start_test_proxied, start_test_proxied_with_tls,
  stop_after_error, stop_connection, stop_controlled, stop_proxied,
  suspend_connection, transaction_act_setup, wait_for_message, wait_for_reset,
}
import driver/servers.{type Server, driver_servers, first_driver_server}
import fixtures/copy_callbacks.{
  type CopyCaller, MemoryPeak, append_row, await_go, binary_copy, caller_told,
  close_at_first_row, collect_row, collect_size, copy_in_setup, copy_inside,
  copy_rows_in, count_and_sample, fail_at_first_row, fail_at_second_row,
  failing_copy_in_setup, failing_copy_out_setup, hang_after_refusal,
  hang_after_rows, hang_at_first_row, keep_sender, kept_sender,
  load_chunks_sampling, read_until_idle, send_across_close,
  send_across_violation, send_after_end, send_after_go, send_after_idle,
  send_bad_row, send_binary, send_csv, send_then_fail, send_three_rows,
  send_twice_after_error, send_until_error, send_until_refused,
  start_copy_caller, stop_at_first_row, stop_then_send, suspend_and_send_nothing,
  suspend_at_first_row,
}
import fixtures/driver_tls.{verify_full}
import gleam/bit_array.{from_string}
import gleam/erlang/process.{type Subject, kill, new_subject, receive, send}
import gleam/int.{to_string}
import gleam/list.{map, try_each}
import gleam/option.{None, Some}
import gleam/result.{map_error, try}
import gleam/string.{repeat}
import matchers/extract_app_failure.{extract_app_failure}
import matchers/extract_chunk_refusal_code.{extract_chunk_refusal_code}
import matchers/extract_command_result.{extract_command_result}
import matchers/extract_command_rows.{extract_command_rows}
import matchers/extract_connection_end.{extract_connection_end}
import matchers/extract_copy_failure.{extract_copy_failure}
import matchers/extract_copy_refusal_code.{extract_copy_refusal_code}
import matchers/extract_ending_report.{extract_ending_report}
import matchers/extract_first.{extract_first}
import matchers/extract_first_of_pair.{extract_first_of_pair}
import matchers/extract_loss_reason.{extract_loss_reason}
import matchers/extract_outcome_tags.{extract_outcome_tags}
import matchers/extract_protocol_violation.{extract_protocol_violation}
import matchers/extract_report_code.{extract_report_code}
import matchers/extract_sampled_peak.{extract_sampled_peak}
import matchers/extract_second_of_pair.{extract_second_of_pair}
import matchers/extract_simple_query_request_failure.{
  extract_simple_query_request_failure,
}
import matchers/within_memory.{within_memory}

/// The bound of the memory of each process during a COPY of 1,000,000
/// rows, in bytes: far less than the 16,000,000 bytes of its data.
const memory_bound = 2_000_000

// Deadlines: one act for two tests --------------------------------------------

/// What a COPY gave, and what the next request on its connection gave.
type CopyAndNext(value, error) {
  CopyAndNext(
    copied: Result(value, error),
    next: Result(List(Outcome(String)), SimpleQueryError(String)),
  )
}

type DirectCopy(value, error) =
  ActOutcome(Connection(String), CopyAndNext(value, error))

type ControlledCopy(value, error) =
  ActOutcome(ControlledConnection, CopyAndNext(value, error))

/// What a COPY whose fold failed gave, and then the transaction status and
/// the answer of a SELECT.
type AfterFailedFold {
  AfterFailedFold(
    copied: Result(Int, CopyError(String, String)),
    status: Result(TransactionStatus, ConnectionStateError),
    next: Result(List(Outcome(String)), SimpleQueryError(String)),
  )
}

/// The answers of a simple query and of a COPY that the produce function of a
/// COPY runs on the same connection.
type InnerAnswers =
  #(
    Result(List(Outcome(String)), SimpleQueryError(String)),
    Result(Int, CopyError(ChunkError(String), String)),
  )

type InsideCopy =
  ActOutcome(Connection(String), Result(Int, CopyError(InnerAnswers, String)))

/// The answer of a COPY whose produce function stopped its connection, and
/// the answer of the chunk that the function sent after the stop.
type StoppedAnswers =
  #(
    Result(Int, CopyError(ChunkError(String), String)),
    Result(Result(Nil, ChunkError(String)), Nil),
  )

type StoppedInside =
  ActOutcome(Connection(String), StoppedAnswers)

// Callers that end in the middle of a COPY: one act for two tests -------------

/// A connection, and a caller process that runs a COPY on it and never
/// ends by itself.
type HungCopy(told) {
  HungCopy(connection: Connection(String), caller: CopyCaller(told))
}

/// What the function of the caller told before the caller was killed, and
/// what the next request on the connection gave after it.
type CallerEnd(told) {
  CallerEnd(
    told: Result(told, Nil),
    next: Result(List(Outcome(String)), SimpleQueryError(String)),
  )
}

type EndedCaller(told) =
  ActOutcome(HungCopy(told), CallerEnd(told))

/// The tests of COPY.
pub fn tests() -> TestSuite {
  suite.group("dream_postgres/internal/driver/connection COPY", [
    connection_tests(),
    controlled_tests(),
    proxied_tests(),
    late_copy_tests(),
    slow_produce_tests(),
    slow_fold_tests(),
    cut_off_fold_tests(),
    held_row_tests(),
    suspended_row_tests(),
    suspended_end_tests(),
    fold_in_transaction_tests(),
    copy_inside_tests(),
    copy_stopping_tests(),
    rows_caller_tests(),
    refusal_caller_tests(),
    row_caller_tests(),
  ])
}

// A connection for each test --------------------------------------------------

fn connection_tests() -> TestSuite {
  describe(
    "with a connection of its own",
    connection_setup(first_driver_server),
    [
      after_each(stop_connection),
      group("on each server", map(driver_servers(), server_tests)),
      group("on the first server", [
        before_each(start_test_connection(first_driver_server)),
        group("memory", memory_tests()),
        group("callers", caller_tests()),
      ]),
    ],
  )
}

fn server_tests(server: Server) -> ContextNode(Connection(String)) {
  group("PostgreSQL " <> to_string(server.version), [
    before_each(start_test_connection(server)),
    group("storing", store_tests()),
    group("both ways", both_ways_tests()),
    group("transactions", transaction_tests()),
    group("refusals", refusal_tests()),
    group("app failures", app_failure_tests()),
    group("no COPY", no_copy_tests()),
  ])
}

fn store_tests() -> List(ContextNode(Connection(String))) {
  [
    group("a COPY FROM STDIN", [
      before_each(run_setup_simple_query(
        "CREATE TEMP TABLE copied (id int, name text)",
      )),
      it(
        "stores the rows of a COPY FROM STDIN and gives their count",
        fn(connection) {
          // Act
          let stored =
            copy_from(
              statement("COPY copied FROM STDIN"),
              Within(5000),
              connection,
              run: send_three_rows,
            )

          // Assert
          stored
          |> should
          |> be_ok
          |> be_equal(3)
          |> or_fail_with("Expected three rows stored")
        },
      ),
      it(
        "stores the rows of a COPY FROM STDIN with no deadline",
        fn(connection) {
          // Act
          let stored =
            copy_from(
              statement("COPY copied FROM STDIN"),
              Unbounded,
              connection,
              run: send_three_rows,
            )

          // Assert
          stored
          |> should
          |> be_ok
          |> be_equal(3)
          |> or_fail_with("Expected three rows stored with no deadline")
        },
      ),
      group("after it", [
        before_each(copy_in_setup("COPY copied FROM STDIN", send_three_rows)),
        it("stores the rows that a COPY FROM STDIN sent", fn(connection) {
          // Act
          let rows =
            run_simple_query(
              statement("SELECT id::text, name FROM copied ORDER BY id"),
              Within(5000),
              connection,
            )

          // Assert
          rows
          |> should
          |> be_ok
          |> extract_first
          |> extract_command_result
          |> extract_command_rows
          |> be_equal([
            [Text(<<"1">>), Text(<<"one">>)],
            [Text(<<"2">>), Text(<<"two">>)],
            [Text(<<"3">>), Text(<<"three">>)],
          ])
          |> or_fail_with("Expected the three rows in the table")
        }),
      ]),
    ]),
    it("reads the rows of a COPY TO STDOUT one at a time", fn(connection) {
      // Act
      let rows =
        copy_to(
          statement(
            "COPY (SELECT n, 'r' || n FROM generate_series(1, 3) n) TO STDOUT",
          ),
          Within(5000),
          [],
          connection,
          run: collect_row,
        )

      // Assert
      rows
      |> should
      |> be_ok
      |> be_equal([<<"3\tr3\n":utf8>>, <<"2\tr2\n":utf8>>, <<"1\tr1\n":utf8>>])
      |> or_fail_with("Expected each row as its own bytes")
    }),
    it("reads the rows of a COPY TO STDOUT with no deadline", fn(connection) {
      // Act
      let rows =
        copy_to(
          statement(
            "COPY (SELECT n, 'r' || n FROM generate_series(1, 3) n) TO STDOUT",
          ),
          Unbounded,
          [],
          connection,
          run: collect_row,
        )

      // Assert
      rows
      |> should
      |> be_ok
      |> be_equal([<<"3\tr3\n":utf8>>, <<"2\tr2\n":utf8>>, <<"1\tr1\n":utf8>>])
      |> or_fail_with("Expected each row with no deadline")
    }),
    it("gives a row that is longer than one read of the socket", fn(connection) {
      // Act
      let sizes =
        copy_to(
          statement("COPY (SELECT repeat('x', 4000000)) TO STDOUT"),
          Within(5000),
          [],
          connection,
          run: collect_size,
        )

      // Assert
      sizes
      |> should
      |> be_ok
      |> be_equal([4_000_001])
      |> or_fail_with("Expected one row of 4,000,001 bytes")
    }),
  ]
}

fn both_ways_tests() -> List(ContextNode(Connection(String))) {
  [
    group("a csv COPY", [
      before_each(run_setup_simple_query(
        "CREATE TEMP TABLE csv (id int, name text)",
      )),
      it("stores the rows of a csv COPY", fn(connection) {
        // Act
        let stored =
          copy_from(
            statement("COPY csv FROM STDIN (FORMAT csv)"),
            Within(5000),
            connection,
            run: send_csv,
          )

        // Assert
        stored
        |> should
        |> be_ok
        |> be_equal(2)
        |> or_fail_with("Expected two csv rows stored")
      }),
      group("after it", [
        before_each(copy_in_setup("COPY csv FROM STDIN (FORMAT csv)", send_csv)),
        it("moves the bytes of a csv COPY both ways", fn(connection) {
          // Act
          let rows =
            copy_to(
              statement("COPY csv TO STDOUT (FORMAT csv)"),
              Within(5000),
              [],
              connection,
              run: collect_row,
            )

          // Assert
          rows
          |> should
          |> be_ok
          |> be_equal([<<"2,\"b,c\"\n":utf8>>, <<"1,a\n":utf8>>])
          |> or_fail_with("Expected the csv rows back")
        }),
      ]),
    ]),
    group("a binary COPY", [
      before_each(run_setup_simple_query("CREATE TEMP TABLE b (n int4)")),
      it("stores the row of a binary COPY", fn(connection) {
        // Act
        let stored =
          copy_from(
            statement("COPY b FROM STDIN (FORMAT binary)"),
            Within(5000),
            connection,
            run: send_binary,
          )

        // Assert
        stored
        |> should
        |> be_ok
        |> be_equal(1)
        |> or_fail_with("Expected one binary row stored")
      }),
      group("after it", [
        before_each(copy_in_setup(
          "COPY b FROM STDIN (FORMAT binary)",
          send_binary,
        )),
        it("moves the bytes of a binary COPY both ways", fn(connection) {
          // Act
          let data =
            copy_to(
              statement("COPY b TO STDOUT (FORMAT binary)"),
              Within(5000),
              <<>>,
              connection,
              run: append_row,
            )

          // Assert
          data
          |> should
          |> be_ok
          |> be_equal(binary_copy())
          |> or_fail_with("Expected the same binary COPY data back")
        }),
      ]),
    ]),
  ]
}

fn transaction_tests() -> List(ContextNode(Connection(String))) {
  [
    group("a COPY in a transaction", [
      before_each(run_setup_simple_query(
        "CREATE TEMP TABLE kept (id int, name text)",
      )),
      before_each(run_setup_simple_query("BEGIN")),
      it(
        "gives the count of a COPY in a transaction that rolls back",
        fn(connection) {
          // Act
          let rolled_back = {
            let copied =
              copy_from(
                statement("COPY kept FROM STDIN"),
                Within(5000),
                connection,
                run: send_three_rows,
              )
            use Nil <- try(run_control_simple_query("ROLLBACK", connection))
            Ok(copied)
          }

          // Assert
          rolled_back
          |> should
          |> be_ok
          |> be_ok
          |> be_equal(3)
          |> or_fail_with("Expected three rows copied before the ROLLBACK")
        },
      ),
      group("rolled back", [
        before_each(copy_in_setup("COPY kept FROM STDIN", send_three_rows)),
        before_each(run_setup_simple_query("ROLLBACK")),
        it("commits and rolls back a COPY with its transaction", fn(connection) {
          // Act
          let count =
            run_simple_query(
              statement("SELECT count(*)::text FROM kept"),
              Within(5000),
              connection,
            )

          // Assert
          count
          |> should
          |> be_ok
          |> extract_first
          |> extract_command_result
          |> extract_command_rows
          |> be_equal([[Text(<<"0">>)]])
          |> or_fail_with("Expected no row after ROLLBACK")
        }),
        group("and a new transaction", committed_tests()),
      ]),
    ]),
    group("a COPY that fails its transaction", [
      before_each(run_setup_simple_query(
        "CREATE TEMP TABLE failing (id int, name text)",
      )),
      before_each(run_setup_simple_query("BEGIN")),
      it("gives the app's failure of a COPY in a transaction", fn(connection) {
        // Act
        let failed =
          copy_from(
            statement("COPY failing FROM STDIN"),
            Within(5000),
            connection,
            run: send_then_fail,
          )

        // Assert
        failed
        |> should
        |> be_error
        |> extract_app_failure
        |> be_equal("stopped")
        |> or_fail_with("Expected the app's failure")
      }),
      group("after it", [
        before_each(failing_copy_in_setup(
          "COPY failing FROM STDIN",
          send_then_fail,
        )),
        it(
          "fails the transaction with a COPY that the app abandoned",
          fn(connection) {
            // Act
            let actual_value = get_transaction_status(connection)

            // Assert
            actual_value
            |> should
            |> be_ok
            |> be_equal(InFailedTransaction)
            |> or_fail_with("Expected a failed transaction")
          },
        ),
      ]),
    ]),
  ]
}

fn committed_tests() -> List(ContextNode(Connection(String))) {
  [
    before_each(run_setup_simple_query("BEGIN")),
    it(
      "gives the count of a COPY in a transaction that commits",
      fn(connection) {
        // Act
        let committed = {
          let copied =
            copy_from(
              statement("COPY kept FROM STDIN"),
              Within(5000),
              connection,
              run: send_three_rows,
            )
          use Nil <- try(run_control_simple_query("COMMIT", connection))
          Ok(copied)
        }

        // Assert
        committed
        |> should
        |> be_ok
        |> be_ok
        |> be_equal(3)
        |> or_fail_with("Expected three rows copied before the COMMIT")
      },
    ),
    group("committed", [
      before_each(copy_in_setup("COPY kept FROM STDIN", send_three_rows)),
      before_each(run_setup_simple_query("COMMIT")),
      it(
        "keeps the rows of a COPY in a transaction that commits",
        fn(connection) {
          // Act
          let count =
            run_simple_query(
              statement("SELECT count(*)::text FROM kept"),
              Within(5000),
              connection,
            )

          // Assert
          count
          |> should
          |> be_ok
          |> extract_first
          |> extract_command_result
          |> extract_command_rows
          |> be_equal([[Text(<<"3">>)]])
          |> or_fail_with("Expected three rows after COMMIT")
        },
      ),
    ]),
  ]
}

fn refusal_tests() -> List(ContextNode(Connection(String))) {
  [
    group("a COPY that the server refuses in the middle", [
      before_each(run_setup_simple_query(
        "CREATE TEMP TABLE refused (id int, name text)",
      )),
      it(
        "ends the COPY at a server error in the middle and stays usable",
        fn(connection) {
          // Act
          let refused =
            copy_from(
              statement("COPY refused FROM STDIN"),
              Within(5000),
              connection,
              run: send_until_refused,
            )

          // Assert
          refused
          |> should
          |> be_error
          |> extract_app_failure
          |> extract_chunk_refusal_code
          |> be_equal("22P02")
          |> or_fail_with("Expected the app's failure with 22P02")
        },
      ),
      group("after it", [
        before_each(failing_copy_in_setup(
          "COPY refused FROM STDIN",
          send_until_refused,
        )),
        it(
          "stores no row of a COPY that the server refused in the middle",
          fn(connection) {
            // Act
            let count =
              run_simple_query(
                statement("SELECT count(*)::text FROM refused"),
                Within(5000),
                connection,
              )

            // Assert
            count
            |> should
            |> be_ok
            |> extract_first
            |> extract_command_result
            |> extract_command_rows
            |> be_equal([[Text(<<"0">>)]])
            |> or_fail_with("Expected no row")
          },
        ),
      ]),
    ]),
    group("a COPY whose data the server refuses", [
      before_each(run_setup_simple_query(
        "CREATE TEMP TABLE bad (id int, name text)",
      )),
      it(
        "gives the server's error when the app sent all its data",
        fn(connection) {
          // Act
          let refused =
            copy_from(
              statement("COPY bad FROM STDIN"),
              Within(5000),
              connection,
              run: send_bad_row,
            )

          // Assert
          refused
          |> should
          |> be_error
          |> extract_copy_refusal_code
          |> be_equal("22P02")
          |> or_fail_with("Expected the server's 22P02")
        },
      ),
      group("after it", [
        before_each(failing_copy_in_setup("COPY bad FROM STDIN", send_bad_row)),
        it(
          "is idle after the server's error for the app's data",
          fn(connection) {
            // Act
            let actual_value = get_transaction_status(connection)

            // Assert
            actual_value
            |> should
            |> be_ok
            |> be_equal(Idle)
            |> or_fail_with("Expected Idle after the server's error")
          },
        ),
      ]),
    ]),
    it(
      "gives the server's error for a COPY of a table that does not exist",
      fn(connection) {
        // Act
        let refused =
          copy_from(
            statement("COPY no_such_table FROM STDIN"),
            Within(5000),
            connection,
            run: send_three_rows,
          )

        // Assert
        refused
        |> should
        |> be_error
        |> extract_copy_refusal_code
        |> be_equal("42P01")
        |> or_fail_with("Expected 42P01")
      },
    ),
  ]
}

fn app_failure_tests() -> List(ContextNode(Connection(String))) {
  [
    group("a COPY that the app abandons", [
      before_each(run_setup_simple_query(
        "CREATE TEMP TABLE abandoned (id int, name text)",
      )),
      it("abandons the COPY with CopyFail when the app fails", fn(connection) {
        // Act
        let failed =
          copy_from(
            statement("COPY abandoned FROM STDIN"),
            Within(5000),
            connection,
            run: send_then_fail,
          )

        // Assert
        failed
        |> should
        |> be_error
        |> extract_app_failure
        |> be_equal("stopped")
        |> or_fail_with("Expected the app's failure")
      }),
      group("after it", [
        before_each(failing_copy_in_setup(
          "COPY abandoned FROM STDIN",
          send_then_fail,
        )),
        it("stores no row of a COPY that the app abandoned", fn(connection) {
          // Act
          let count =
            run_simple_query(
              statement("SELECT count(*)::text FROM abandoned"),
              Within(5000),
              connection,
            )

          // Assert
          count
          |> should
          |> be_ok
          |> extract_first
          |> extract_command_result
          |> extract_command_rows
          |> be_equal([[Text(<<"0">>)]])
          |> or_fail_with("Expected no row stored")
        }),
      ]),
    ]),
    it("gives the app's failure of a fold of a COPY TO STDOUT", fn(connection) {
      // Act
      let failed =
        copy_to(
          statement(
            "COPY (SELECT n FROM generate_series(1, 100000) n) TO STDOUT",
          ),
          Within(5000),
          0,
          connection,
          run: fail_at_second_row,
        )

      // Assert
      failed
      |> should
      |> be_error
      |> extract_app_failure
      |> be_equal("enough")
      |> or_fail_with("Expected the app's failure")
    }),
    group("after a fold that failed", [
      before_each(failing_copy_out_setup(
        "COPY (SELECT n FROM generate_series(1, 100000) n) TO STDOUT",
        0,
        fail_at_second_row,
      )),
      it(
        "reads the rest of a COPY TO STDOUT when the app fails",
        fn(connection) {
          // Act
          let next =
            run_simple_query(statement("SELECT 7"), Within(5000), connection)

          // Assert
          next
          |> should
          |> be_ok
          |> extract_outcome_tags
          |> be_equal(["SELECT 1"])
          |> or_fail_with("Expected a usable connection")
        },
      ),
    ]),
  ]
}

fn no_copy_tests() -> List(ContextNode(Connection(String))) {
  [
    it("gives what ran in place of the COPY", fn(connection) {
      // Act
      let select =
        copy_from(
          statement("SELECT 1"),
          Within(5000),
          connection,
          run: send_three_rows,
        )

      // Assert
      select
      |> should
      |> be_error
      |> be_equal(
        CopyNotStarted(
          Some(Outcome(
            columns: [],
            result: CommandResult([[Text(<<"1":utf8>>)]], "SELECT 1", 1),
            notices: [],
            notifications: [],
            transaction_status: Idle,
          )),
        ),
      )
      |> or_fail_with("Expected the SELECT")
    }),
    group("a table that no COPY reaches", [
      before_each(run_setup_simple_query(
        "CREATE TEMP TABLE other (id int, name text)",
      )),
      it(
        "gives the COPY TO STDOUT that copy_from ran in place of a COPY",
        fn(connection) {
          // Act
          let out =
            copy_from(
              statement("COPY other TO STDOUT"),
              Within(5000),
              connection,
              run: send_three_rows,
            )

          // Assert
          out
          |> should
          |> be_error
          |> be_equal(
            CopyNotStarted(
              Some(Outcome(
                columns: [],
                result: CommandResult([], "COPY 0", 0),
                notices: [],
                notifications: [],
                transaction_status: Idle,
              )),
            ),
          )
          |> or_fail_with("Expected the COPY TO STDOUT")
        },
      ),
      it(
        "gives no outcome for a COPY FROM STDIN that copy_to refused",
        fn(connection) {
          // Act
          let into =
            copy_to(
              statement("COPY other FROM STDIN"),
              Within(5000),
              [],
              connection,
              run: collect_row,
            )

          // Assert
          into
          |> should
          |> be_error
          |> be_equal(CopyNotStarted(None))
          |> or_fail_with("Expected no outcome for the refused COPY")
        },
      ),
      group("after COPYs that did not start", [
        before_each(failing_copy_in_setup("SELECT 1", send_three_rows)),
        before_each(failing_copy_in_setup(
          "COPY other TO STDOUT",
          send_three_rows,
        )),
        before_each(failing_copy_out_setup(
          "COPY other FROM STDIN",
          [],
          collect_row,
        )),
        it("stores no row of a COPY that did not start", fn(connection) {
          // Act
          let count =
            run_simple_query(
              statement("SELECT count(*)::text FROM other"),
              Within(5000),
              connection,
            )

          // Assert
          count
          |> should
          |> be_ok
          |> extract_first
          |> extract_command_result
          |> extract_command_rows
          |> be_equal([[Text(<<"0">>)]])
          |> or_fail_with("Expected no row")
        }),
      ]),
    ]),
  ]
}

fn memory_tests() -> List(ContextNode(Connection(String))) {
  [
    group("a load", [
      before_each(run_setup_simple_query(
        "CREATE TEMP TABLE loaded (n int, name text)",
      )),
      it("keeps the memory flat while it loads 1,000,000 rows", fn(connection) {
        // Arrange
        let peaks = new_subject()
        let connection_pid = pid_of(connection)

        // Act
        let stored =
          copy_from(
            statement("COPY loaded FROM STDIN"),
            Within(5000),
            connection,
            run: load_chunks_sampling(_, connection_pid, peaks),
          )

        // Assert
        stored
        |> should
        |> be_ok
        |> extract_sampled_peak(from: peaks)
        |> within_memory(memory_bound, 0)
        |> be_equal(1_000_000)
        |> or_fail_with("Expected 1,000,000 rows stored")
      }),
    ]),
    it("keeps the memory flat while it reads 1,000,000 rows", fn(connection) {
      // Arrange
      let connection_pid = pid_of(connection)

      // Act
      let counted =
        copy_to(
          statement(
            "COPY (SELECT n, 'some text' FROM generate_series(1, 1000000) n) TO STDOUT",
          ),
          Within(60_000),
          #(0, MemoryPeak(0, 0, 0)),
          connection,
          run: fn(sampled, row) {
            count_and_sample(sampled, row, connection_pid)
          },
        )

      // Assert
      counted
      |> should
      |> be_ok
      |> within_memory(memory_bound, 1)
      |> be_equal(1_000_000)
      |> or_fail_with("Expected 1,000,000 rows read")
    }),
  ]
}

fn caller_tests() -> List(ContextNode(Connection(String))) {
  [
    it("ignores the DOWN of a process that it does not watch", fn(connection) {
      // Act
      send_stray_down(pid_of(connection))
      let next =
        run_simple_query(statement("SELECT 10"), Within(5000), connection)

      // Assert
      next
      |> should
      |> be_ok
      |> extract_outcome_tags
      |> be_equal(["SELECT 1"])
      |> or_fail_with("Expected the connection to work")
    }),
    it(
      "gives CopyFailed(ConnectionProcessDown) to a fold that stopped its connection",
      fn(connection) {
        // Act
        let copied =
          copy_to(
            statement("COPY (SELECT generate_series(1, 10)) TO STDOUT"),
            Within(5000),
            False,
            connection,
            run: fn(stopped, row) {
              stop_at_first_row(stopped, row, connection)
            },
          )

        // Assert
        copied
        |> should
        |> be_error
        |> be_equal(CopyFailed(ConnectionProcessDown))
        |> or_fail_with("Expected the wait for the next row to see the end")
      },
    ),
    group("a COPY whose app keeps its sender", [
      before_each(run_setup_simple_query(
        "CREATE TEMP TABLE stale (id int, name text)",
      )),
      it("gives the count of a COPY whose app sent nothing", fn(connection) {
        // Arrange
        let senders = new_subject()

        // Act
        let stored =
          copy_from(
            statement("COPY stale FROM STDIN"),
            Within(5000),
            connection,
            run: keep_sender(_, senders),
          )

        // Assert
        stored
        |> should
        |> be_ok
        |> be_equal(0)
        |> or_fail_with("Expected no row stored")
      }),
      it("refuses a chunk after its COPY ended", fn(connection) {
        // Act
        let late = {
          let senders = new_subject()
          use _stored <- try(
            copy_rows_in("COPY stale FROM STDIN", connection, run: keep_sender(
              _,
              senders,
            )),
          )
          use sender <- try(kept_sender(senders))
          Ok(run_chunk_write(sender, <<"1\tone\n":utf8>>))
        }

        // Assert
        late
        |> should
        |> be_ok
        |> be_error
        |> be_equal(ChunkCopyNotRunning)
        |> or_fail_with("Expected ChunkCopyNotRunning")
      }),
    ]),
    group("a COPY that a CHECK constraint refuses", [
      before_each(run_setup_simple_query(
        "CREATE TEMP TABLE again (id int CHECK (id < 2), name text)",
      )),
      it(
        "gives the app the refusal of a row by a CHECK constraint",
        fn(connection) {
          // Act
          let refused =
            copy_from(
              statement("COPY again FROM STDIN"),
              Within(5000),
              connection,
              run: send_twice_after_error,
            )

          // Assert
          refused
          |> should
          |> be_error
          |> extract_app_failure
          |> extract_first_of_pair
          |> extract_chunk_refusal_code
          |> be_equal("23514")
          |> or_fail_with("Expected 23514 for the refused row")
        },
      ),
      it(
        "gives the error of the COPY again to a chunk after it",
        fn(connection) {
          // Act
          let refused =
            copy_from(
              statement("COPY again FROM STDIN"),
              Within(5000),
              connection,
              run: send_twice_after_error,
            )

          // Assert
          refused
          |> should
          |> be_error
          |> extract_app_failure
          |> extract_second_of_pair
          |> be_error
          |> extract_chunk_refusal_code
          |> be_equal("23514")
          |> or_fail_with("Expected 23514 for the chunk after the error")
        },
      ),
    ]),
    it(
      "refuses a COPY with a zero byte before it sends anything",
      fn(connection) {
        // Act
        let refused =
          copy_from(
            statement("COPY t FROM STDIN\u{0000}"),
            Within(5000),
            connection,
            run: send_three_rows,
          )

        // Assert
        refused
        |> should
        |> be_error
        |> be_equal(CopyUnencodable(ZeroByteInString("query")))
        |> or_fail_with("Expected CopyUnencodable")
      },
    ),
  ]
}

// A connection with a control connection for each test -----------------------

fn controlled_tests() -> TestSuite {
  describe("with a control connection", controlled_setup(first_driver_server), [
    after_each(stop_controlled),
    group("on each server", map(driver_servers(), session_end_tests)),
  ])
}

fn session_end_tests(server: Server) -> ContextNode(ControlledConnection) {
  group("PostgreSQL " <> to_string(server.version), [
    before_each(start_test_controlled(server)),
    before_each(run_controlled_setup_simple_query(
      "CREATE TEMP TABLE ended (id int, name text)",
    )),
    it(
      "gives the end of the session in the middle of a COPY",
      fn(controlled: ControlledConnection) {
        // Act
        let ended =
          copy_from(
            statement("COPY ended FROM STDIN"),
            Within(5000),
            controlled.connection,
            run: send_after_end(_, controlled.backend_pid, controlled.control),
          )

        // Assert
        ended
        |> should
        |> be_error
        |> extract_copy_failure
        |> extract_connection_end
        |> extract_ending_report
        |> extract_report_code
        |> be_equal("57P01")
        |> or_fail_with("Expected the server's 57P01")
      },
    ),
  ])
}

// A proxied connection for each test ------------------------------------------

fn proxied_tests() -> TestSuite {
  describe("through a proxy", proxied_setup(60_000, first_driver_server), [
    after_each(stop_proxied),
    group("losses", loss_tests()),
    // The server's FATAL error is in the connection process's mailbox, and
    // the socket was reset, when a request comes: its write fails.
    group("writes after the server's last error", write_failure_tests()),
    group("writes after a reset of a TLS connection", [
      before_each(start_test_proxied_with_tls(
        60_000,
        verify_full(),
        first_driver_server,
      )),
      it(
        "gives the failure of a TLS write after a reset",
        fn(proxied: ProxiedConnection) {
          // Act
          let answer = {
            let pid = pid_of(proxied.connection)
            suspend_connection(proxied.connection)
            let caller =
              start_caller(fn() {
                run_simple_query(
                  statement("SELECT 1"),
                  Within(5000),
                  proxied.connection,
                )
              })
            use _requested <- try(wait_for_message(pid, ["request"], 1_000_000))
            reset_client(proxied.proxy)
            use _reset <- try(wait_for_message(
              pid,
              ["ssl_closed", "ssl_error"],
              1_000_000,
            ))
            resume_connection(proxied.connection)
            caller_answer(caller)
          }

          // Assert
          answer
          |> should
          |> be_ok
          |> be_error
          |> be_equal(
            SimpleQueryRequestFailed(
              ConnectionEnded(ConnectionLost(SocketFailed(SocketClosed))),
            ),
          )
          |> or_fail_with("Expected the loss by the closed socket")
        },
      ),
    ]),
  ])
}

fn loss_tests() -> List(ContextNode(ProxiedConnection)) {
  [
    before_each(start_test_proxied(60_000, first_driver_server)),
    group("a COPY whose socket closes", [
      before_each(run_proxied_setup_simple_query(
        "CREATE TEMP TABLE lost (id int, name text)",
      )),
      it(
        "gives the loss of the connection in the middle of a COPY",
        fn(proxied: ProxiedConnection) {
          // Act
          let actual_value =
            copy_from(
              statement("COPY lost FROM STDIN"),
              Within(5000),
              proxied.connection,
              run: send_across_close(_, proxied.proxy),
            )

          // Assert
          actual_value
          |> should
          |> be_error
          |> extract_copy_failure
          |> extract_loss_reason
          |> or_fail_with("Expected the loss of the connection")
        },
      ),
    ]),
    group("a COPY that gets a message out of place", [
      before_each(run_proxied_setup_simple_query(
        "CREATE TEMP TABLE broken (id int, name text)",
      )),
      it(
        "gives a violation in the middle of a COPY",
        fn(proxied: ProxiedConnection) {
          // Act
          let actual_value =
            copy_from(
              statement("COPY broken FROM STDIN"),
              Within(5000),
              proxied.connection,
              run: send_across_violation(_, proxied.proxy),
            )

          // Assert
          actual_value
          |> should
          |> be_error
          |> extract_copy_failure
          |> extract_protocol_violation
          |> or_fail_with("Expected the violation")
        },
      ),
    ]),
    it(
      "refuses a chunk after the server ended its COPY",
      fn(proxied: ProxiedConnection) {
        // Arrange
        answer_next_request(proxied.proxy, <<
          "1", 4:32, "2", 4:32, "G", 7:32, 0, 0:16, "C", 11:32, "COPY 0":utf8, 0,
          "Z", 5:32, "I":utf8,
        >>)

        // Act
        let refused =
          copy_from(
            statement("COPY ended FROM STDIN"),
            Within(5000),
            proxied.connection,
            run: send_bad_row,
          )

        // Assert
        refused
        |> should
        |> be_error
        |> be_equal(AppFailed(ChunkCopyNotRunning))
        |> or_fail_with("Expected the chunk to meet the end of the COPY")
      },
    ),
    it(
      "loses the connection when a chunk cannot be sent in time",
      fn(proxied: ProxiedConnection) {
        // Arrange
        answer_next_request(proxied.proxy, <<
          "1", 4:32, "2", 4:32, "G", 7:32, 0, 0:16,
        >>)
        let chunk = from_string(repeat("x", 65_536))

        // Act
        let lost =
          copy_from(
            statement("COPY t FROM STDIN"),
            Within(5000),
            proxied.connection,
            run: send_until_error(_, chunk),
          )

        // Assert
        lost
        |> should
        |> be_error
        |> extract_copy_failure
        |> be_equal(ConnectionEnded(ConnectionLost(ServerStoppedReading)))
        |> or_fail_with("Expected the loss by a send timeout")
      },
    ),
    it(
      "gives the loss of the connection to the next row of a COPY",
      fn(proxied: ProxiedConnection) {
        // Act
        let actual_value =
          copy_to(
            statement(
              "COPY (SELECT n FROM generate_series(1, 1000000) n) TO STDOUT",
            ),
            Within(5000),
            False,
            proxied.connection,
            run: fn(closed, row) {
              close_at_first_row(closed, row, proxied.proxy)
            },
          )

        // Assert
        actual_value
        |> should
        |> be_error
        |> extract_copy_failure
        |> be_equal(ConnectionEnded(ConnectionLost(SocketFailed(SocketClosed))))
        |> or_fail_with("Expected the loss of the connection")
      },
    ),
  ]
}

fn write_failure_tests() -> List(ContextNode(ProxiedConnection)) {
  [
    before_each(start_test_proxied(60_000, first_driver_server)),
    it(
      "gives the server's last error when a write fails after it",
      fn(proxied: ProxiedConnection) {
        // Act
        let answer = {
          let pid = pid_of(proxied.connection)
          suspend_connection(proxied.connection)
          let caller =
            start_caller(fn() {
              run_simple_query(
                statement("SELECT 1"),
                Within(5000),
                proxied.connection,
              )
            })
          use _requested <- try(wait_for_message(pid, ["request"], 1_000_000))
          inject(proxied.proxy, fatal_error_bytes())
          use _delivered <- try(wait_for_message(pid, ["tcp"], 1_000_000))
          reset_client(proxied.proxy)
          use _reset <- try(wait_for_reset(pid, 1_000_000))
          resume_connection(proxied.connection)
          caller_answer(caller)
        }

        // Assert
        answer
        |> should
        |> be_ok
        |> be_error
        |> extract_simple_query_request_failure
        |> extract_connection_end
        |> extract_ending_report
        |> extract_report_code
        |> be_equal("57P01")
        |> or_fail_with("Expected the FATAL 57P01, not the failed write")
      },
    ),
    group("a COPY that waits for go", [
      before_each(run_proxied_setup_simple_query(
        "CREATE TEMP TABLE gated (id int, name text)",
      )),
      it(
        "gives the server's last error when a chunk fails after it",
        fn(proxied: ProxiedConnection) {
          // Act
          let answer = {
            let pid = pid_of(proxied.connection)
            let started = new_subject()
            let caller =
              start_caller(fn() {
                copy_from(
                  statement("COPY gated FROM STDIN"),
                  Within(5000),
                  proxied.connection,
                  run: send_after_go(_, started),
                )
              })
            use go <- try(await_go(started))
            suspend_connection(proxied.connection)
            send(go, Nil)
            use _chunk_sent <- try(wait_for_message(
              pid,
              ["send_chunk"],
              1_000_000,
            ))
            inject(proxied.proxy, fatal_error_bytes())
            use _delivered <- try(wait_for_message(pid, ["tcp"], 1_000_000))
            reset_client(proxied.proxy)
            use _reset <- try(wait_for_reset(pid, 1_000_000))
            resume_connection(proxied.connection)
            caller_answer(caller)
          }

          // Assert
          answer
          |> should
          |> be_ok
          |> be_error
          |> extract_copy_failure
          |> extract_connection_end
          |> extract_ending_report
          |> extract_report_code
          |> be_equal("57P01")
          |> or_fail_with("Expected the FATAL 57P01, not the failed chunk")
        },
      ),
    ]),
  ]
}

/// A COPY FROM STDIN whose app sends until the deadline of 300
/// milliseconds ends it, and the count of its table after it.
fn copy_past_deadline(
  connection: Connection(String),
) -> Result(CopyAndNext(Int, CopyError(ChunkError(String), String)), String) {
  use Nil <- try(run_control_simple_query(
    "CREATE TEMP TABLE late (id int, name text)",
    connection,
  ))
  let chunk = from_string(repeat("1\tone\n", 1000))
  let copied =
    copy_from(
      statement("COPY late FROM STDIN"),
      Within(300),
      connection,
      run: send_until_error(_, chunk),
    )
  let next =
    run_simple_query(
      statement("SELECT count(*)::text FROM late"),
      Within(5000),
      connection,
    )
  Ok(CopyAndNext(copied:, next:))
}

fn late_copy_tests() -> TestSuite {
  describe(
    "a COPY FROM STDIN past its deadline",
    connection_act_setup(first_driver_server, run: copy_past_deadline),
    [
      it(
        "ends a COPY FROM STDIN at its deadline while the app sends",
        fn(shared: DirectCopy(Int, CopyError(ChunkError(String), String))) {
          // Act
          let actual_value = shared.outcome.copied

          // Assert
          actual_value
          |> should
          |> be_error
          |> extract_copy_failure
          |> be_equal(DeadlinePassed(cancelled: True))
          |> or_fail_with("Expected DeadlinePassed(True)")
        },
      ),
      it(
        "stores no row of a COPY FROM STDIN that passed its deadline",
        fn(shared: DirectCopy(Int, CopyError(ChunkError(String), String))) {
          // Act
          let actual_value = shared.outcome.next

          // Assert
          actual_value
          |> should
          |> be_ok
          |> extract_first
          |> extract_command_result
          |> extract_command_rows
          |> be_equal([[Text(<<"0">>)]])
          |> or_fail_with("Expected no row stored")
        },
      ),
    ],
  )
}

/// A COPY FROM STDIN whose app sends nothing until its backend is idle,
/// past the deadline of 300 milliseconds, and the count of its table after
/// it.
fn copy_slowly(
  controlled: ControlledConnection,
) -> Result(CopyAndNext(Int, CopyError(ChunkError(String), String)), String) {
  use Nil <- try(run_control_simple_query(
    "CREATE TEMP TABLE idle (id int, name text)",
    controlled.connection,
  ))
  let copied =
    copy_from(
      statement("COPY idle FROM STDIN"),
      Within(300),
      controlled.connection,
      run: send_after_idle(_, controlled.backend_pid, controlled.control),
    )
  let next =
    run_simple_query(
      statement("SELECT count(*)::text FROM idle"),
      Within(5000),
      controlled.connection,
    )
  Ok(CopyAndNext(copied:, next:))
}

fn slow_produce_tests() -> TestSuite {
  describe(
    "a slow produce function",
    controlled_act_setup(first_driver_server, run: copy_slowly),
    [
      it(
        "cuts off a slow produce function at its deadline",
        fn(shared: ControlledCopy(Int, CopyError(ChunkError(String), String))) {
          // Act
          let actual_value = shared.outcome.copied

          // Assert
          actual_value
          |> should
          |> be_error
          |> extract_copy_failure
          |> be_equal(DeadlinePassed(cancelled: True))
          |> or_fail_with("Expected the end of the COPY at the deadline")
        },
      ),
      it(
        "stores no row of a slow produce function",
        fn(shared: ControlledCopy(Int, CopyError(ChunkError(String), String))) {
          // Act
          let actual_value = shared.outcome.next

          // Assert
          actual_value
          |> should
          |> be_ok
          |> extract_first
          |> extract_command_result
          |> extract_command_rows
          |> be_equal([[Text(<<"0">>)]])
          |> or_fail_with("Expected no row stored")
        },
      ),
    ],
  )
}

/// A COPY TO STDOUT whose fold holds the first row until its backend is
/// idle, past the deadline of 300 milliseconds, and a simple query after it.
fn read_slowly(
  controlled: ControlledConnection,
) -> Result(CopyAndNext(Bool, CopyError(ChunkError(String), String)), String) {
  let copied =
    copy_to(
      statement("COPY (SELECT n FROM generate_series(1, 10000000) n) TO STDOUT"),
      Within(300),
      False,
      controlled.connection,
      run: fn(waited, row) {
        read_until_idle(waited, row, controlled.backend_pid, controlled.control)
      },
    )
  let next =
    run_simple_query(statement("SELECT 8"), Within(5000), controlled.connection)
  Ok(CopyAndNext(copied:, next:))
}

fn slow_fold_tests() -> TestSuite {
  describe(
    "a slow fold",
    controlled_act_setup(first_driver_server, run: read_slowly),
    [
      it(
        "cuts off a slow fold at its deadline",
        fn(shared: ControlledCopy(Bool, CopyError(ChunkError(String), String))) {
          // Act
          let actual_value = shared.outcome.copied

          // Assert
          actual_value
          |> should
          |> be_error
          |> extract_copy_failure
          |> be_equal(DeadlinePassed(cancelled: True))
          |> or_fail_with("Expected DeadlinePassed(True)")
        },
      ),
      it(
        "stays usable after a slow fold passed its deadline",
        fn(shared: ControlledCopy(Bool, CopyError(ChunkError(String), String))) {
          // Act
          let actual_value = shared.outcome.next

          // Assert
          actual_value
          |> should
          |> be_ok
          |> extract_outcome_tags
          |> be_equal(["SELECT 1"])
          |> or_fail_with("Expected a usable connection")
        },
      ),
    ],
  )
}

/// A COPY TO STDOUT of 10,000,000 rows whose fold fails at the first row,
/// so the deadline of 300 milliseconds ends the reading of the rest, and
/// a simple query after it.
fn read_after_failed_fold(
  connection: Connection(String),
) -> Result(CopyAndNext(Int, CopyError(String, String)), String) {
  let copied =
    copy_to(
      statement("COPY (SELECT n FROM generate_series(1, 10000000) n) TO STDOUT"),
      Within(300),
      0,
      connection,
      run: fail_at_first_row,
    )
  let next = run_simple_query(statement("SELECT 9"), Within(5000), connection)
  Ok(CopyAndNext(copied:, next:))
}

fn cut_off_fold_tests() -> TestSuite {
  describe(
    "the rest of a COPY after a failed fold",
    connection_act_setup(first_driver_server, run: read_after_failed_fold),
    [
      it(
        "cuts off the reading of the rest after a failed fold",
        fn(shared: DirectCopy(Int, CopyError(String, String))) {
          // Act
          let actual_value = shared.outcome.copied

          // Assert
          actual_value
          |> should
          |> be_error
          |> extract_copy_failure
          |> be_equal(DeadlinePassed(cancelled: True))
          |> or_fail_with(
            "Expected the deadline to end the reading of the rest",
          )
        },
      ),
      it(
        "stays usable after the deadline cut off the rest of a COPY",
        fn(shared: DirectCopy(Int, CopyError(String, String))) {
          // Act
          let actual_value = shared.outcome.next

          // Assert
          actual_value
          |> should
          |> be_ok
          |> extract_outcome_tags
          |> be_equal(["SELECT 1"])
          |> or_fail_with("Expected a usable connection")
        },
      ),
    ],
  )
}

/// A COPY TO STDOUT of 10,000,000 rows that the server streams, whose
/// fold holds the first row until its backend is idle, past the deadline
/// of 300 milliseconds. The fold takes its row after the driver stopped
/// the COPY.
fn hold_first_row(
  controlled: ControlledConnection,
) -> Result(Result(Bool, CopyError(ChunkError(String), String)), String) {
  Ok(
    copy_to(
      statement("COPY (SELECT generate_series(1, 10000000)) TO STDOUT"),
      Within(300),
      False,
      controlled.connection,
      run: fn(waited, row) {
        read_until_idle(waited, row, controlled.backend_pid, controlled.control)
      },
    ),
  )
}

fn held_row_tests() -> TestSuite {
  describe(
    "a fold that holds its first row past the deadline",
    controlled_act_setup(first_driver_server, run: hold_first_row),
    [
      it(
        "gives the deadline to a fold that took its row after the deadline",
        fn(
          shared: ActOutcome(
            ControlledConnection,
            Result(Bool, CopyError(ChunkError(String), String)),
          ),
        ) {
          // Act
          let actual_value = shared.outcome

          // Assert
          actual_value
          |> should
          |> be_error
          |> extract_copy_failure
          |> be_equal(DeadlinePassed(cancelled: True))
          |> or_fail_with("Expected DeadlinePassed(True)")
        },
      ),
    ],
  )
}

/// A COPY TO STDOUT whose fold suspends the connection process at the
/// first row, with a deadline of 300 milliseconds. The process resumes
/// after the COPY returned.
fn read_from_suspended(
  connection: Connection(String),
) -> Result(Result(Bool, CopyError(Nil, String)), String) {
  let copied =
    copy_to(
      statement("COPY (SELECT generate_series(1, 10)) TO STDOUT"),
      Within(300),
      False,
      connection,
      run: fn(suspended, row) {
        suspend_at_first_row(suspended, row, connection)
      },
    )
  resume_connection(connection)
  Ok(copied)
}

fn suspended_row_tests() -> TestSuite {
  describe(
    "a COPY TO STDOUT whose connection process does not answer",
    short_wait_act_setup(first_driver_server, run: read_from_suspended),
    [
      it(
        "ends the wait for the next row when the process does not answer",
        fn(
          shared: ActOutcome(
            Connection(String),
            Result(Bool, CopyError(Nil, String)),
          ),
        ) {
          // Act
          let actual_value = shared.outcome

          // Assert
          actual_value
          |> should
          |> be_error
          |> be_equal(CopyFailed(DeadlinePassed(cancelled: False)))
          |> or_fail_with("Expected the wait to end at its limit")
        },
      ),
    ],
  )
}

/// A COPY FROM STDIN whose produce function suspends the connection
/// process, with a deadline of 300 milliseconds. The process resumes
/// after the COPY returned.
fn end_on_suspended(
  connection: Connection(String),
) -> Result(Result(Int, CopyError(ChunkError(String), String)), String) {
  use Nil <- try(run_control_simple_query(
    "CREATE TEMP TABLE suspended (id int, name text)",
    connection,
  ))
  let copied =
    copy_from(
      statement("COPY suspended FROM STDIN"),
      Within(300),
      connection,
      run: suspend_and_send_nothing(_, connection),
    )
  resume_connection(connection)
  Ok(copied)
}

fn suspended_end_tests() -> TestSuite {
  describe(
    "a COPY FROM STDIN whose connection process does not answer",
    short_wait_act_setup(first_driver_server, run: end_on_suspended),
    [
      it(
        "ends the wait for the end when the process does not answer",
        fn(
          shared: ActOutcome(
            Connection(String),
            Result(Int, CopyError(ChunkError(String), String)),
          ),
        ) {
          // Act
          let actual_value = shared.outcome

          // Assert
          actual_value
          |> should
          |> be_error
          |> be_equal(CopyFailed(DeadlinePassed(cancelled: False)))
          |> or_fail_with("Expected the wait to end at its limit")
        },
      ),
    ],
  )
}

/// Inside a transaction, a COPY TO STDOUT of 100,000 rows whose fold
/// fails at the first row, then the transaction status and a SELECT.
fn fail_fold_in_transaction(
  connection: Connection(String),
) -> Result(AfterFailedFold, String) {
  let copied =
    copy_to(
      statement("COPY (SELECT generate_series(1, 100000)) TO STDOUT"),
      Within(5000),
      0,
      connection,
      run: fail_at_first_row,
    )
  let status = get_transaction_status(connection)
  let next = run_simple_query(statement("SELECT 9"), Within(5000), connection)
  Ok(AfterFailedFold(copied:, status:, next:))
}

fn fold_in_transaction_tests() -> TestSuite {
  describe(
    "a failed fold inside a transaction",
    transaction_act_setup(first_driver_server, run: fail_fold_in_transaction),
    [
      it(
        "gives AppFailed for the fold that failed in a transaction",
        fn(shared: ActOutcome(Connection(String), AfterFailedFold)) {
          // Act
          let actual_value = shared.outcome.copied

          // Assert
          actual_value
          |> should
          |> be_error
          |> be_equal(AppFailed("enough"))
          |> or_fail_with("Expected AppFailed with the fold's reason")
        },
      ),
      it(
        "keeps the transaction open after a failed fold",
        fn(shared: ActOutcome(Connection(String), AfterFailedFold)) {
          // Act
          let actual_value = shared.outcome.status

          // Assert
          actual_value
          |> should
          |> be_ok
          |> be_equal(InTransaction)
          |> or_fail_with("Expected InTransaction after the failed fold")
        },
      ),
      it(
        "runs a SELECT in the transaction after a failed fold",
        fn(shared: ActOutcome(Connection(String), AfterFailedFold)) {
          // Act
          let actual_value = shared.outcome.next

          // Assert
          actual_value
          |> should
          |> be_ok
          |> extract_outcome_tags
          |> be_equal(["SELECT 1"])
          |> or_fail_with("Expected the SELECT to run in the transaction")
        },
      ),
    ],
  )
}

/// A COPY FROM STDIN whose produce function runs a simple query and a second
/// COPY on the same connection, each with a deadline of 50 milliseconds.
fn copy_inside_copy(
  connection: Connection(String),
) -> Result(Result(Int, CopyError(InnerAnswers, String)), String) {
  use Nil <- try(run_control_simple_query(
    "CREATE TEMP TABLE waiting (id int, name text)",
    connection,
  ))
  Ok(
    copy_from(
      statement("COPY waiting FROM STDIN"),
      Within(5000),
      connection,
      run: copy_inside(_, connection),
    ),
  )
}

fn copy_inside_tests() -> TestSuite {
  describe(
    "requests of the caller inside its COPY",
    connection_act_setup(first_driver_server, run: copy_inside_copy),
    [
      it(
        "serves no other request of the caller while its COPY runs",
        fn(shared: InsideCopy) {
          // Act
          let actual_value = shared.outcome

          // Assert
          actual_value
          |> should
          |> be_error
          |> extract_app_failure
          |> extract_first_of_pair
          |> be_error
          |> be_equal(
            SimpleQueryRequestFailed(DeadlinePassed(cancelled: False)),
          )
          |> or_fail_with(
            "Expected the inner simple query to wait to its deadline",
          )
        },
      ),
      it(
        "serves no other COPY of the caller while its COPY runs",
        fn(shared: InsideCopy) {
          // Act
          let actual_value = shared.outcome

          // Assert
          actual_value
          |> should
          |> be_error
          |> extract_app_failure
          |> extract_second_of_pair
          |> be_error
          |> extract_copy_failure
          |> be_equal(DeadlinePassed(cancelled: False))
          |> or_fail_with("Expected the inner COPY to wait to its deadline")
        },
      ),
    ],
  )
}

/// A COPY FROM STDIN whose produce function stops the connection, then
/// sends a row.
fn copy_stopping_its_connection(
  connection: Connection(String),
) -> Result(StoppedAnswers, String) {
  use Nil <- try(run_control_simple_query(
    "CREATE TEMP TABLE stopped (id int, name text)",
    connection,
  ))
  let told = new_subject()
  let copied =
    copy_from(
      statement("COPY stopped FROM STDIN"),
      Within(5000),
      connection,
      run: stop_then_send(_, told, connection),
    )
  Ok(#(copied, receive(told, 0)))
}

fn copy_stopping_tests() -> TestSuite {
  describe(
    "a COPY whose function stops its connection",
    connection_act_setup(first_driver_server, run: copy_stopping_its_connection),
    [
      it(
        "gives the chunk after the stop ChunkFailed(ConnectionProcessDown)",
        fn(shared: StoppedInside) {
          // Act
          let actual_value =
            shared.outcome
            |> should
            |> extract_second_of_pair

          // Assert
          actual_value
          |> be_ok
          |> be_error
          |> be_equal(ChunkFailed(ConnectionProcessDown))
          |> or_fail_with("Expected the chunk to find the process gone")
        },
      ),
      it(
        "gives the COPY CopyFailed(ConnectionProcessDown) at its end",
        fn(shared: StoppedInside) {
          // Act
          let actual_value =
            shared.outcome
            |> should
            |> extract_first_of_pair

          // Assert
          actual_value
          |> be_error
          |> be_equal(CopyFailed(ConnectionProcessDown))
          |> or_fail_with("Expected the end to find the process gone")
        },
      ),
    ],
  )
}

/// The context of a describe whose tests check one caller that ends in the
/// middle of a COPY: the setup runs `simple_queries` on a new connection, starts
/// a caller that runs `copy` on it, waits until the caller tells what its
/// function did, kills it, and runs `next_sql`. The teardown kills the
/// caller and stops the connection.
fn hung_copy_setup(
  simple_queries: List(String),
  copy: fn(Subject(told), Connection(String)) -> answer,
  next_sql: String,
) -> Context(EndedCaller(told)) {
  act_setup(
    start: fn() { start_hung_copy(simple_queries, copy) },
    stop: stop_hung_copy,
    act: end_caller(_, next_sql),
  )
}

fn start_hung_copy(
  simple_queries: List(String),
  copy: fn(Subject(told), Connection(String)) -> answer,
) -> Result(HungCopy(told), String) {
  use connection <- try(start_connection(first_driver_server.port))
  use Nil <- try(
    try_each(simple_queries, run_control_simple_query(_, connection))
    |> map_error(stop_after_error(_, connection)),
  )
  Ok(HungCopy(connection:, caller: start_copy_caller(copy(_, connection))))
}

fn stop_hung_copy(hung: HungCopy(told)) -> Result(Nil, String) {
  kill(hung.caller.pid)
  stop_connection(hung.connection)
}

fn end_caller(
  hung: HungCopy(told),
  next_sql: String,
) -> Result(CallerEnd(told), String) {
  let told = caller_told(hung.caller)
  kill(hung.caller.pid)
  let next =
    run_simple_query(statement(next_sql), Within(5000), hung.connection)
  Ok(CallerEnd(told:, next:))
}

fn rows_caller_tests() -> TestSuite {
  describe(
    "a caller that ends after it sent rows",
    hung_copy_setup(
      ["CREATE TEMP TABLE hung (id int, name text)"],
      hang_after_rows,
      "SELECT count(*)::text FROM hung",
    ),
    [
      it(
        "tells that the caller sent its rows before it ends",
        fn(shared: EndedCaller(String)) {
          // Act
          let actual_value = shared.outcome.told

          // Assert
          actual_value
          |> should
          |> be_ok
          |> be_equal("sent")
          |> or_fail_with("Expected the caller to send its rows")
        },
      ),
      it(
        "abandons a COPY FROM STDIN when its caller ends",
        fn(shared: EndedCaller(String)) {
          // Act
          let actual_value = shared.outcome.next

          // Assert
          actual_value
          |> should
          |> be_ok
          |> extract_first
          |> extract_command_result
          |> extract_command_rows
          |> be_equal([[Text(<<"0">>)]])
          |> or_fail_with("Expected no row stored, and a usable connection")
        },
      ),
    ],
  )
}

fn refusal_caller_tests() -> TestSuite {
  describe(
    "a caller that ends after the server refused its row",
    hung_copy_setup(
      ["CREATE TEMP TABLE hung (id int, name text)"],
      hang_after_refusal,
      "SELECT count(*)::text FROM hung",
    ),
    [
      it(
        "tells the caller the server's refusal of its row",
        fn(shared: EndedCaller(Result(Nil, ChunkError(String)))) {
          // Act
          let actual_value = shared.outcome.told

          // Assert
          actual_value
          |> should
          |> be_ok
          |> be_error
          |> extract_chunk_refusal_code
          |> be_equal("22P02")
          |> or_fail_with("Expected the refusal")
        },
      ),
      it(
        "drops the end of a COPY when its caller ends before it took it",
        fn(shared: EndedCaller(Result(Nil, ChunkError(String)))) {
          // Act
          let actual_value = shared.outcome.next

          // Assert
          actual_value
          |> should
          |> be_ok
          |> extract_first
          |> extract_command_result
          |> extract_command_rows
          |> be_equal([[Text(<<"0">>)]])
          |> or_fail_with("Expected a usable connection after the refusal")
        },
      ),
    ],
  )
}

fn row_caller_tests() -> TestSuite {
  describe(
    "a caller that ends while it holds a row",
    hung_copy_setup([], hang_at_first_row, "SELECT 9"),
    [
      it(
        "tells that the caller holds the first row before it ends",
        fn(shared: EndedCaller(String)) {
          // Act
          let actual_value = shared.outcome.told

          // Assert
          actual_value
          |> should
          |> be_ok
          |> be_equal("row")
          |> or_fail_with("Expected the caller to hold a row")
        },
      ),
      it(
        "reads the rest of a COPY TO STDOUT when its caller ends",
        fn(shared: EndedCaller(String)) {
          // Act
          let actual_value = shared.outcome.next

          // Assert
          actual_value
          |> should
          |> be_ok
          |> extract_outcome_tags
          |> be_equal(["SELECT 1"])
          |> or_fail_with("Expected a usable connection")
        },
      ),
    ],
  )
}
