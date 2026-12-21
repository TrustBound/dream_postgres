//// The runners on the executor of a driver connection, against PostgreSQL
//// 16 to 19, and the client reason of each driver error.
////
//// Each server has one connection and one type catalog for all of its
//// tests. A test that writes rows makes its own temporary table, so no
//// table stays on the server.

import dream_postgres/codec.{
  array, codec_to_hidden, int, nullable, numeric, text,
}
import dream_postgres/error.{
  BytesBeforeTlsHandshake, CertificateHostMismatch, ChannelBindingRequiresTls,
  ClosedByServer, ColumnCountMismatch, ColumnTypeMismatch, ConnectionBroke,
  ConnectionRefused, CopyData, CopyDone, CopyNotRunning, CopyQueryHasParameters,
  CopyStatementRefused, HostNotFound, InvalidConfig, InvalidPoolSize,
  NoConnection, OsError, OsRefused, ParameterDescription, ParameterTypeMismatch,
  PoolHasNoDatabase, PoolInitFailed, PoolProcessExited, PoolStartFailed,
  PoolStartTimedOut, PostgresError, QueryTimeout, ReadingSqlRows,
  RequestNotWritable, Reset, ScramFailed, Server, ServerHasNoTls,
  SetupProcessExited, SqlStatementFailed, StatementChangedDuringRun, TlsAlert,
  TooManyRows, UndecodableLoginMessage, UndecodableServerMessage,
  UnexpectedCatalogAnswer, UnexpectedLoginMessage, UnexpectedNull,
  UnexpectedServerMessage, postgres_error_to_dream_error, report_to_server_error,
}
import dream_postgres/internal/driver/catalog.{LoadFailed}
import dream_postgres/internal/driver/catalog_table
import dream_postgres/internal/driver/channel_binding
import dream_postgres/internal/driver/connection/event.{
  LoginRequiresTls, LoginSocketFailed, LoginUndecodable, ProtocolViolation,
  ServerEndedConnection, ServerStoppedReading, SetupExited, SocketFailed,
  TransportRefused,
} as connection_event
import dream_postgres/internal/driver/connection/outcome as connection_outcome
import dream_postgres/internal/driver/connection/request_failure.{
  AppFailed, ChunkCopyNotRunning, ChunkFailed, ChunkRefused, ConnectionEnded,
  CopyFailed, CopyNotConnected, CopyRefused, CopyUnencodable, DeadlinePassed,
  FixedStatementAnswerUnexpected, FixedStatementFailed,
  FixedStatementNotConnected, FixedStatementRefused, NoAnswerInTime,
  PrepareFailed, PrepareNotConnected, PrepareRefused, PrepareUnencodable,
  ProcessGone, RunCopyRefused, RunNotConnected, RunRefused, RunStatementChanged,
  RunUnencodable, SimpleQueryCopyRefused, SimpleQueryFailed,
  SimpleQueryNotConnected, SimpleQueryRefused, SimpleQueryRequestFailed,
  SimpleQueryUnencodable,
} as connection_request_failure
import dream_postgres/internal/driver/deadline.{Unbounded, Within}
import dream_postgres/internal/driver/login.{
  CleartextLogin, GssLogin, KerberosV5Login, Md5Login, SaslLogin, ScramLogin,
  ScramServerFinalFailed, ScramServerFirstFailed, ServerRejectedLogin, SspiLogin,
  TrustLogin, UnexpectedMessage,
}
import dream_postgres/internal/driver/login/login_config
import dream_postgres/internal/driver/message.{
  BinaryFormat, CopyDataFromServer, CopyDoneFromServer, Idle,
  ParameterDescriptions,
}
import dream_postgres/internal/driver/pool/pool_failure.{
  HoldDeadlinePassed, InvalidSize, NoDatabase, PoolProcessStartFailed,
}
import dream_postgres/internal/driver/query/step.{ReadingSimpleQueryRows} as query_step
import dream_postgres/internal/driver/scram
import dream_postgres/internal/driver/transport.{
  BytesBeforeTls, ConnectRefused, ConnectUnlisted, ConnectionReset,
  DnsLookupFailed, HostNameMismatch, OtherTlsFailure, SendFailed,
  ServerRefusedTls, SocketClosed,
}
import dream_postgres/internal/query/definition.{parameter, query}
import dream_postgres/internal/query/query_end.{
  EndsAt, NoEnd, get_next_call_deadline, monotonic_milliseconds,
}
import dream_postgres/internal/query/runner.{
  DatabaseLayer, StatementChanged, affected, load_optional_row, one,
}
import dream_postgres/posix.{Ehostunreach}
import dream_postgres/raw.{StatementDescription, Text}
import dream_postgres/row.{column, row, row_to_hidden, single}
import dream_postgres/sql_state.{SyntaxError, UniqueViolation}
import dream_test/context.{setup}
import dream_test/matchers.{
  be_equal, be_error, be_none, be_ok, be_some, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit
import dream_test/unit_context.{before_all, describe, group, it}
import fixtures/driver_errors.{
  undecodable_message, unexpected_message, unexpected_message_in_phase,
}
import fixtures/driver_outcomes.{insert_outcome}
import fixtures/executor_sessions.{choose_version, start, stop}
import fixtures/server_reports.{administrator_shutdown, unique_violation}
import fixtures/server_versions.{group_name}
import gleam/dynamic.{string}
import gleam/erlang/process.{Abnormal, Killed, Normal}
import gleam/list.{map}
import gleam/option.{None, Some}
import gleam/otp/actor.{InitExited, InitFailed, InitTimeout}
import gleam/result.{try}
import matchers/have_cause.{have_cause}
import matchers/have_kind_and_sql_state.{have_kind_and_sql_state}
import matchers/have_reason.{have_reason}
import matchers/have_sql_state_message_position.{have_sql_state_message_position}
import matchers/map_address_fault.{map_address_fault}
import matchers/map_catalog_error.{map_catalog_error}
import matchers/map_checkout_error.{map_checkout_error}
import matchers/map_chunk_error.{map_chunk_error}
import matchers/map_connect_failure.{map_connect_failure}
import matchers/map_connection_state_error.{map_connection_state_error}
import matchers/map_copy_error.{map_copy_error}
import matchers/map_login_config_fault.{map_login_config_fault}
import matchers/map_pool_start_error.{map_pool_start_error}
import matchers/map_prepare_error.{map_prepare_error}
import matchers/map_request_failure.{map_request_failure}
import matchers/map_run_error.{map_run_error}
import matchers/map_run_failure.{map_run_failure}
import matchers/map_simple_query_error.{map_simple_query_error}
import matchers/run_on_executor.{run_on_executor}
import matchers/run_on_executor_with_deadline.{run_on_executor_with_deadline}
import matchers/run_simple_query_on_server.{run_simple_query_on_server}

/// The runners on the executor of a driver connection to each server.
pub fn tests() -> TestSuite {
  describe(
    "the driver executor on PostgreSQL 16 to 19",
    setup(start, teardown: stop),
    map(server_versions.all(), fn(version) {
      group(group_name(version), [
        before_all(choose_version(version)),
        it(
          "all reads int, text, nullable, numeric and array columns",
          fn(sessions) {
            // Act
            let actual_value =
              sessions
              |> should
              |> run_on_executor(fn(executor) {
                runner.all(
                  query(
                    "SELECT * FROM (VALUES "
                    <> "(1, 'one'::text, NULL::int4, 1.50::numeric, ARRAY[1, 2]), "
                    <> "(2, 'two'::text, 7, 0.25, ARRAY[]::int4[])"
                    <> ") AS mixed(id, name, maybe, amount, items) ORDER BY id",
                  ),
                  {
                    use id <- column(int)
                    use name <- column(text)
                    use maybe <- column(nullable(int))
                    use amount <- column(numeric)
                    use items <- column(array(int))
                    row(#(id, name, maybe, amount, items))
                  }
                    |> row_to_hidden,
                  DatabaseLayer(executor),
                  [],
                )
              })

            // Assert
            actual_value
            |> be_ok()
            |> be_equal([
              #(1, "one", None, "1.50", [1, 2]),
              #(2, "two", Some(7), "0.25", []),
            ])
            |> or_fail_with("Expected the two rows with each column read")
          },
        ),
        it("one reads the one row", fn(sessions) {
          // Act
          let actual_value =
            sessions
            |> should
            |> run_on_executor(fn(executor) {
              one(
                query("SELECT 41 + $1")
                  |> parameter(codec_to_hidden(int), 1),
                row_to_hidden(single(int)),
                DatabaseLayer(executor),
                [],
              )
            })

          // Assert
          actual_value
          |> be_ok()
          |> be_equal(42)
          |> or_fail_with("Expected 41 + 1 to be 42")
        }),
        it("maybe_one gives None for no row", fn(sessions) {
          // Act
          let actual_value =
            sessions
            |> should
            |> run_on_executor(fn(executor) {
              load_optional_row(
                query("SELECT generate_series(1, $1)")
                  |> parameter(codec_to_hidden(int), 0),
                row_to_hidden(single(int)),
                DatabaseLayer(executor),
                [],
              )
            })

          // Assert
          actual_value
          |> be_ok()
          |> be_none()
          |> or_fail_with("Expected None for a series of no rows")
        }),
        it("maybe_one gives the one row", fn(sessions) {
          // Act
          let actual_value =
            sessions
            |> should
            |> run_on_executor(fn(executor) {
              load_optional_row(
                query("SELECT generate_series(1, $1)")
                  |> parameter(codec_to_hidden(int), 1),
                row_to_hidden(single(int)),
                DatabaseLayer(executor),
                [],
              )
            })

          // Assert
          actual_value
          |> be_ok()
          |> be_some()
          |> be_equal(1)
          |> or_fail_with("Expected the one row 1")
        }),
        it("maybe_one gives TooManyRows for two rows", fn(sessions) {
          // Act
          let actual_value =
            sessions
            |> should
            |> run_on_executor(fn(executor) {
              load_optional_row(
                query("SELECT generate_series(1, $1)")
                  |> parameter(codec_to_hidden(int), 2),
                row_to_hidden(single(int)),
                DatabaseLayer(executor),
                [],
              )
            })

          // Assert
          actual_value
          |> be_error()
          |> have_cause()
          |> have_reason()
          |> be_equal(TooManyRows(count: 2))
          |> or_fail_with("Expected TooManyRows with a count of 2")
        }),
        it("affected gives the counts of an INSERT and an UPDATE", fn(sessions) {
          // Act
          let actual_value =
            sessions
            |> should
            |> run_simple_query_on_server(
              "CREATE TEMP TABLE executor_counts (id int4)",
            )

          // Assert
          actual_value
          |> run_on_executor(fn(executor) {
            use inserted <- try(
              affected(
                query(
                  "INSERT INTO executor_counts SELECT generate_series(1, 3)",
                ),
                DatabaseLayer(executor),
                [],
              ),
            )
            use updated <- try(
              affected(
                query("UPDATE executor_counts SET id = id + 10 WHERE id > $1")
                  |> parameter(codec_to_hidden(int), 1),
                DatabaseLayer(executor),
                [],
              ),
            )
            Ok(#(inserted, updated))
          })
          |> be_ok()
          |> be_equal(#(3, 2))
          |> or_fail_with("Expected 3 rows inserted and 2 rows updated")
        }),
        it(
          "a parameter whose codec does not fit its type runs nothing",
          fn(sessions) {
            // Act
            let actual_value =
              sessions
              |> should
              |> run_simple_query_on_server(
                "CREATE TEMP TABLE executor_mismatch (id int4)",
              )

            // Assert
            actual_value
            |> run_on_executor(fn(executor) {
              let inserted =
                affected(
                  query("INSERT INTO executor_mismatch VALUES ($1)")
                    |> parameter(codec_to_hidden(text), "1"),
                  DatabaseLayer(executor),
                  [],
                )
              use count <- try(
                one(
                  query("SELECT count(*) FROM executor_mismatch"),
                  row_to_hidden(single(int)),
                  DatabaseLayer(executor),
                  [],
                ),
              )
              Ok(#(inserted, count))
            })
            |> be_ok()
            |> be_equal(#(
              Error(
                postgres_error_to_dream_error(PostgresError(
                  query_name: None,
                  sql: Some("INSERT INTO executor_mismatch VALUES ($1)"),
                  reason: ParameterTypeMismatch(
                    position: 1,
                    database_type: "int4",
                    codec: "text",
                  ),
                )),
              ),
              0,
            ))
            |> or_fail_with("Expected text to refuse int4, and no row inserted")
          },
        ),
        it(
          "INSERT RETURNING with a wrong row reader inserts no row",
          fn(sessions) {
            // Act
            let actual_value =
              sessions
              |> should
              |> run_simple_query_on_server(
                "CREATE TEMP TABLE executor_returning (id int4)",
              )

            // Assert
            actual_value
            |> run_on_executor(fn(executor) {
              let inserted =
                one(
                  query(
                    "INSERT INTO executor_returning VALUES (5) RETURNING id",
                  ),
                  row_to_hidden(single(text)),
                  DatabaseLayer(executor),
                  [],
                )
              use count <- try(
                one(
                  query("SELECT count(*) FROM executor_returning"),
                  row_to_hidden(single(int)),
                  DatabaseLayer(executor),
                  [],
                ),
              )
              Ok(#(inserted, count))
            })
            |> be_ok()
            |> be_equal(#(
              Error(
                postgres_error_to_dream_error(PostgresError(
                  query_name: None,
                  sql: Some(
                    "INSERT INTO executor_returning VALUES (5) RETURNING id",
                  ),
                  reason: ColumnTypeMismatch(
                    position: 1,
                    name: "id",
                    database_type: "int4",
                    codec: "text",
                  ),
                )),
              ),
              0,
            ))
            |> or_fail_with("Expected text to refuse the int4 id, and no row")
          },
        ),
        it(
          "NULL read with a codec that is never NULL is UnexpectedNull",
          fn(sessions) {
            // Act
            let actual_value =
              sessions
              |> should
              |> run_on_executor(fn(executor) {
                one(
                  query("SELECT NULL::int4 AS total"),
                  row_to_hidden(single(int)),
                  DatabaseLayer(executor),
                  [],
                )
              })

            // Assert
            actual_value
            |> be_error()
            |> have_cause()
            |> have_reason()
            |> be_equal(UnexpectedNull(position: 1, name: "total"))
            |> or_fail_with("Expected UnexpectedNull for the column total")
          },
        ),
        it(
          "a unique violation is Server with its SQLSTATE, and Conflict",
          fn(sessions) {
            // Act
            let actual_value =
              sessions
              |> should
              |> run_simple_query_on_server(
                "CREATE TEMP TABLE executor_unique (id int4); "
                <> "CREATE UNIQUE INDEX executor_unique_id ON executor_unique (id); "
                <> "INSERT INTO executor_unique VALUES (1)",
              )

            // Assert
            actual_value
            |> run_on_executor(fn(executor) {
              affected(
                query("INSERT INTO executor_unique VALUES ($1)")
                  |> parameter(codec_to_hidden(int), 1),
                DatabaseLayer(executor),
                [],
              )
            })
            |> be_error()
            |> have_kind_and_sql_state()
            |> be_equal(#("conflict", Some(UniqueViolation)))
            |> or_fail_with("Expected a conflict with the SQLSTATE 23505")
          },
        ),
        it("a syntax error gives the server's report", fn(sessions) {
          // Act
          let actual_value =
            sessions
            |> should
            |> run_on_executor(fn(executor) {
              runner.all(
                query("SELEC 1"),
                row_to_hidden(single(int)),
                DatabaseLayer(executor),
                [],
              )
            })

          // Assert
          actual_value
          |> be_error()
          |> have_sql_state_message_position()
          |> be_equal(#(
            SyntaxError,
            "syntax error at or near \"SELEC\"",
            Some(1),
          ))
          |> or_fail_with("Expected the syntax error at SELEC, at position 1")
        }),
        it(
          "a deadline of 500 ms on pg_sleep(5) is a cancelled QueryTimeout",
          fn(sessions) {
            // Act
            let actual_value =
              sessions
              |> should
              |> run_on_executor_with_deadline(Within(500), fn(executor) {
                affected(
                  query("SELECT pg_sleep(5)"),
                  DatabaseLayer(executor),
                  [],
                )
              })

            // Assert
            actual_value
            |> be_error()
            |> have_cause()
            |> have_reason()
            |> be_equal(QueryTimeout(stopped_on_server: True))
            |> or_fail_with(
              "Expected QueryTimeout with the cancel confirmed after 500 ms",
            )
          },
        ),
        it(
          "checks again after a table changed, and refuses the old reader",
          fn(sessions) {
            // Act
            let actual_value =
              sessions
              |> should
              |> run_simple_query_on_server(
                "CREATE TEMP TABLE changing_table (id int4); INSERT INTO changing_table VALUES (1)",
              )

            // Assert
            actual_value
            |> run_on_executor(fn(executor) {
              let select_all = query("SELECT * FROM changing_table")
              use _first <- try(
                runner.all(
                  select_all,
                  row_to_hidden(single(int)),
                  DatabaseLayer(executor),
                  [],
                ),
              )
              use _altered <- try(
                affected(
                  query("ALTER TABLE changing_table ADD COLUMN note text"),
                  DatabaseLayer(executor),
                  [],
                ),
              )
              runner.all(
                select_all,
                row_to_hidden(single(int)),
                DatabaseLayer(executor),
                [],
              )
            })
            |> be_error()
            |> have_cause()
            |> have_reason()
            |> be_equal(ColumnCountMismatch(expected: 1, got: 2))
            |> or_fail_with("Expected the reader of 1 column to refuse 2")
          },
        ),
        it("SQL with a zero byte is RequestNotWritable", fn(sessions) {
          // Act
          let actual_value =
            sessions
            |> should
            |> run_on_executor(fn(executor) {
              affected(query("SELECT 1\u{0000}"), DatabaseLayer(executor), [])
            })

          // Assert
          actual_value
          |> be_error()
          |> have_cause()
          |> have_reason()
          |> be_equal(RequestNotWritable(error.ZeroByteInString("query")))
          |> or_fail_with("Expected the zero byte in the query to be refused")
        }),
        it("a COPY statement is CopyStatementRefused", fn(sessions) {
          // Act
          let actual_value =
            sessions
            |> should
            |> run_on_executor(fn(executor) {
              affected(
                query("COPY (SELECT 1) TO STDOUT"),
                DatabaseLayer(executor),
                [],
              )
            })

          // Assert
          actual_value
          |> be_error()
          |> have_cause()
          |> have_reason()
          |> be_equal(CopyStatementRefused(statements_run: 0))
          |> or_fail_with("Expected the COPY statement to be refused")
        }),
      ])
    }),
  )
}

/// The client reason of each driver error that the servers do not give.
pub fn mapping_tests() -> TestSuite {
  unit.describe("the client reason of each driver error", [
    unit.group("driver errors", [
      unit.it("a refused statement is Server", fn() {
        // Arrange
        let report = administrator_shutdown()

        // Act
        let actual_value =
          RunRefused(report, Idle)
          |> should
          |> map_run_error()

        // Assert
        actual_value
        |> be_equal(Server(report_to_server_error(report)))
        |> or_fail_with("Expected the report as a Server reason")
      }),
      unit.it(
        "a failed later statement of a `run_sql` call is SqlStatementFailed",
        fn() {
          // Arrange
          let report = administrator_shutdown()

          // Act
          let actual_value =
            SimpleQueryFailed([insert_outcome()], report, Idle)
            |> should
            |> map_simple_query_error()

          // Assert
          actual_value
          |> be_equal(SqlStatementFailed(
            statements_run: 1,
            server_error: report_to_server_error(report),
          ))
          |> or_fail_with(
            "Expected SqlStatementFailed after 1 statement with the report",
          )
        },
      ),
      unit.it("an ended connection is Server", fn() {
        // Arrange
        let report = administrator_shutdown()

        // Act
        let actual_value =
          ConnectionEnded(ServerEndedConnection(report))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(Server(report_to_server_error(report)))
        |> or_fail_with("Expected the report of the end as a Server reason")
      }),
      unit.it(
        "a statement that changed where the client cannot check it again is StatementChangedDuringRun",
        fn() {
          // Act
          let actual_value =
            RunStatementChanged(StatementDescription([], []))
            |> should
            |> map_run_error()

          // Assert
          actual_value
          |> be_equal(StatementChangedDuringRun)
          |> or_fail_with("Expected StatementChangedDuringRun")
        },
      ),
      unit.it("no call starts after the deadline of the query", fn() {
        // Arrange
        let ended = EndsAt(at_milliseconds: monotonic_milliseconds())

        // Act
        let call_deadline = get_next_call_deadline(ended)

        // Assert
        call_deadline
        |> should
        |> be_error()
        |> be_equal(QueryTimeout(stopped_on_server: True))
        |> or_fail_with("Expected QueryTimeout at the deadline")
      }),
      unit.it("each call of a query with no timeout has no deadline", fn() {
        // Act
        let actual_value = get_next_call_deadline(NoEnd)

        // Assert
        actual_value
        |> should
        |> be_ok()
        |> be_equal(Unbounded)
        |> or_fail_with("Expected no deadline for the call")
      }),
      unit.it("a passed deadline is QueryTimeout", fn() {
        // Act
        let actual_value =
          DeadlinePassed(True)
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(QueryTimeout(stopped_on_server: True))
        |> or_fail_with("Expected QueryTimeout")
      }),
      unit.it(
        "SQL that ran to its end and started no COPY is CopyNotStarted",
        fn() {
          // Act
          let actual_value =
            connection_request_failure.CopyNotStarted(
              completed: Some(insert_outcome()),
            )
            |> should
            |> map_copy_error()

          // Assert
          actual_value
          |> be_equal(error.CopyNotStarted(statement_ran: True))
          |> or_fail_with("Expected CopyNotStarted(statement_ran: True)")
        },
      ),
      unit.it(
        "a passed deadline with no confirmed cancel is QueryTimeout",
        fn() {
          // Act
          let actual_value =
            DeadlinePassed(False)
            |> should
            |> map_request_failure()

          // Assert
          actual_value
          |> be_equal(QueryTimeout(stopped_on_server: False))
          |> or_fail_with("Expected QueryTimeout(stopped_on_server: False)")
        },
      ),
      unit.it("SQL that starts no COPY is CopyNotStarted", fn() {
        // Act
        let actual_value =
          connection_request_failure.CopyNotStarted(completed: None)
          |> should
          |> map_copy_error()

        // Assert
        actual_value
        |> be_equal(error.CopyNotStarted(statement_ran: False))
        |> or_fail_with("Expected CopyNotStarted")
      }),
      unit.it("a chunk for a COPY that ended is CopyNotRunning", fn() {
        // Act
        let actual_value =
          ChunkCopyNotRunning
          |> should
          |> map_chunk_error()

        // Assert
        actual_value
        |> be_equal(CopyNotRunning)
        |> or_fail_with("Expected CopyNotRunning")
      }),
      unit.it("a failed COPY function gives its own reason", fn() {
        // Act
        let actual_value =
          AppFailed(CopyQueryHasParameters(1))
          |> should
          |> map_copy_error()

        // Assert
        actual_value
        |> be_equal(CopyQueryHasParameters(1))
        |> or_fail_with("Expected the reason of the function")
      }),
      unit.it("a COPY that failed on its connection gives its reason", fn() {
        // Act
        let actual_value =
          CopyFailed(DeadlinePassed(False))
          |> should
          |> map_copy_error()

        // Assert
        actual_value
        |> be_equal(QueryTimeout(stopped_on_server: False))
        |> or_fail_with("Expected QueryTimeout")
      }),
      unit.it("a process that is down is ConnectionProcessDown", fn() {
        // Act
        let actual_value =
          connection_request_failure.ConnectionProcessDown
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(error.ConnectionProcessDown)
        |> or_fail_with("Expected ConnectionProcessDown")
      }),
      unit.it("an undecodable message is UndecodableServerMessage", fn() {
        // Act
        let actual_value =
          undecodable_message(message.UnknownMessageType(33))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UndecodableServerMessage(error.UnknownMessageType(33)))
        |> or_fail_with(
          "Expected UndecodableServerMessage(UnknownMessageType(33))",
        )
      }),
      unit.it("a message between requests is UnexpectedIdleMessage", fn() {
        // Act
        let actual_value =
          ConnectionEnded(
            ProtocolViolation(connection_outcome.UnexpectedIdleMessage(
              message.BindComplete,
            )),
          )
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(error.UnexpectedIdleMessage(error.BindComplete))
        |> or_fail_with("Expected UnexpectedIdleMessage(BindComplete)")
      }),
    ]),
    unit.group("loss reasons", [
      unit.it("a close after a deadline is ConnectionLost", fn() {
        // Act
        let actual_value =
          ConnectionEnded(connection_event.ConnectionLost(
            connection_event.ClosedAfterDeadline,
          ))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(error.ConnectionLost(error.ClosedAfterDeadline))
        |> or_fail_with("Expected ConnectionLost(ClosedAfterDeadline)")
      }),
      unit.it("a server that stopped reading is ConnectionLost", fn() {
        // Act
        let actual_value =
          ConnectionEnded(connection_event.ConnectionLost(ServerStoppedReading))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(error.ConnectionLost(error.SendTimedOut))
        |> or_fail_with("Expected ConnectionLost(SendTimedOut)")
      }),
      unit.it("a closed socket is ConnectionLost", fn() {
        // Act
        let actual_value =
          ConnectionEnded(
            connection_event.ConnectionLost(SocketFailed(SocketClosed)),
          )
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(error.ConnectionLost(ClosedByServer))
        |> or_fail_with("Expected ConnectionLost(ClosedByServer)")
      }),
      unit.it("a reset is ConnectionLost", fn() {
        // Act
        let actual_value =
          ConnectionEnded(
            connection_event.ConnectionLost(SocketFailed(ConnectionReset)),
          )
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(error.ConnectionLost(Reset))
        |> or_fail_with("Expected ConnectionLost(Reset)")
      }),
      unit.it("a TLS alert is ConnectionLost", fn() {
        // Act
        let actual_value =
          ConnectionEnded(
            connection_event.ConnectionLost(
              SocketFailed(transport.TlsAlertRaised("bad_record_mac")),
            ),
          )
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(
          error.ConnectionLost(error.TlsAlertRaised("bad_record_mac")),
        )
        |> or_fail_with(
          "Expected ConnectionLost(TlsAlertRaised(\"bad_record_mac\"))",
        )
      }),
      unit.it("a listed OS error is ConnectionLost", fn() {
        // Act
        let actual_value =
          ConnectionEnded(
            connection_event.ConnectionLost(
              SocketFailed(transport.Unlisted("ehostunreach")),
            ),
          )
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(error.ConnectionLost(OsError(Ehostunreach)))
        |> or_fail_with("Expected ConnectionLost(OsError(Ehostunreach))")
      }),
      unit.it("an OS error that is not listed is ConnectionLost", fn() {
        // Act
        let actual_value =
          ConnectionEnded(
            connection_event.ConnectionLost(
              SocketFailed(transport.Unlisted("errno_999")),
            ),
          )
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(error.ConnectionLost(OsError(posix.Unlisted("errno_999"))))
        |> or_fail_with(
          "Expected ConnectionLost(OsError(Unlisted(\"errno_999\")))",
        )
      }),
    ]),
    unit.group("prepare errors", [
      unit.it("a failed request is its reason", fn() {
        // Act
        let actual_value =
          PrepareFailed(connection_request_failure.ConnectionProcessDown)
          |> should
          |> map_prepare_error()

        // Assert
        actual_value
        |> be_equal(error.ConnectionProcessDown)
        |> or_fail_with("Expected ConnectionProcessDown")
      }),
      unit.it("a connection that has not logged in yet is ConnectFailed", fn() {
        // Act
        let actual_value =
          PrepareNotConnected(TransportRefused(ConnectRefused))
          |> should
          |> map_prepare_error()

        // Assert
        actual_value
        |> be_equal(
          error.ConnectFailed(ConnectionRefused(host: "db.example", port: 5432)),
        )
        |> or_fail_with(
          "Expected ConnectFailed(ConnectionRefused) for db.example on port 5432",
        )
      }),
      unit.it("an unwritable statement is RequestNotWritable", fn() {
        // Act
        let actual_value =
          PrepareUnencodable(message.ZeroByteInString("query"))
          |> should
          |> map_prepare_error()

        // Assert
        actual_value
        |> be_equal(RequestNotWritable(error.ZeroByteInString("query")))
        |> or_fail_with(
          "Expected RequestNotWritable(ZeroByteInString(\"query\"))",
        )
      }),
      unit.it("a refused statement is Server", fn() {
        // Act
        let actual_value =
          PrepareRefused(administrator_shutdown(), Idle)
          |> should
          |> map_prepare_error()

        // Assert
        actual_value
        |> be_equal(Server(report_to_server_error(administrator_shutdown())))
        |> or_fail_with("Expected the report as a Server reason")
      }),
      unit.it("a refused statement keeps every field of its report", fn() {
        // Act
        let actual_value =
          PrepareRefused(unique_violation("ERROR"), Idle)
          |> should
          |> map_prepare_error()

        // Assert
        actual_value
        |> be_equal(Server(report_to_server_error(unique_violation("ERROR"))))
        |> or_fail_with("Expected every field of the report, field 90 too")
      }),
    ]),
    unit.group("run errors", [
      unit.it("a failed request is its reason", fn() {
        // Act
        let actual_value =
          connection_request_failure.RunFailed(DeadlinePassed(True))
          |> should
          |> map_run_error()

        // Assert
        actual_value
        |> be_equal(QueryTimeout(stopped_on_server: True))
        |> or_fail_with("Expected QueryTimeout")
      }),
      unit.it("a connection that has not logged in yet is ConnectFailed", fn() {
        // Act
        let actual_value =
          RunNotConnected(TransportRefused(ConnectRefused))
          |> should
          |> map_run_error()

        // Assert
        actual_value
        |> be_equal(
          error.ConnectFailed(ConnectionRefused(host: "db.example", port: 5432)),
        )
        |> or_fail_with(
          "Expected ConnectFailed(ConnectionRefused) for db.example on port 5432",
        )
      }),
      unit.it("a COPY statement is CopyStatementRefused", fn() {
        // Act
        let actual_value =
          RunCopyRefused
          |> should
          |> map_run_error()

        // Assert
        actual_value
        |> be_equal(CopyStatementRefused(statements_run: 0))
        |> or_fail_with("Expected CopyStatementRefused")
      }),
    ]),
    unit.group("run failures for the runner", [
      unit.it("a changed statement goes back to the runner", fn() {
        // Act
        let actual_value =
          RunStatementChanged(StatementDescription([], []))
          |> should
          |> map_run_failure()

        // Assert
        actual_value
        |> be_equal(StatementChanged(StatementDescription([], [])))
        |> or_fail_with("Expected StatementChanged with the new description")
      }),
      unit.it("a failed request is RunFailed", fn() {
        // Act
        let actual_value =
          connection_request_failure.RunFailed(
            connection_request_failure.ConnectionProcessDown,
          )
          |> should
          |> map_run_failure()

        // Assert
        actual_value
        |> be_equal(runner.RunFailed(error.ConnectionProcessDown))
        |> or_fail_with("Expected RunFailed(ConnectionProcessDown)")
      }),
      unit.it("a connection that has not logged in yet is RunFailed", fn() {
        // Act
        let actual_value =
          RunNotConnected(TransportRefused(ConnectRefused))
          |> should
          |> map_run_failure()

        // Assert
        actual_value
        |> be_equal(
          runner.RunFailed(
            error.ConnectFailed(ConnectionRefused(
              host: "db.example",
              port: 5432,
            )),
          ),
        )
        |> or_fail_with("Expected RunFailed(ConnectFailed(ConnectionRefused))")
      }),
      unit.it("an unwritable statement is RunFailed", fn() {
        // Act
        let actual_value =
          RunUnencodable(message.ZeroByteInString("query"))
          |> should
          |> map_run_failure()

        // Assert
        actual_value
        |> be_equal(
          runner.RunFailed(RequestNotWritable(error.ZeroByteInString("query"))),
        )
        |> or_fail_with(
          "Expected RunFailed(RequestNotWritable(ZeroByteInString(\"query\")))",
        )
      }),
      unit.it("a refused statement is RunFailed", fn() {
        // Act
        let actual_value =
          RunRefused(administrator_shutdown(), Idle)
          |> should
          |> map_run_failure()

        // Assert
        actual_value
        |> be_equal(
          runner.RunFailed(
            Server(report_to_server_error(administrator_shutdown())),
          ),
        )
        |> or_fail_with("Expected RunFailed with the report as a Server reason")
      }),
      unit.it("a COPY statement is RunFailed", fn() {
        // Act
        let actual_value =
          RunCopyRefused
          |> should
          |> map_run_failure()

        // Assert
        actual_value
        |> be_equal(runner.RunFailed(CopyStatementRefused(statements_run: 0)))
        |> or_fail_with("Expected RunFailed(CopyStatementRefused)")
      }),
    ]),
    unit.group("run_sql errors", [
      unit.it("a failed request is its reason", fn() {
        // Act
        let actual_value =
          SimpleQueryRequestFailed(
            connection_request_failure.ConnectionProcessDown,
          )
          |> should
          |> map_simple_query_error()

        // Assert
        actual_value
        |> be_equal(error.ConnectionProcessDown)
        |> or_fail_with("Expected ConnectionProcessDown")
      }),
      unit.it("a connection that has not logged in yet is ConnectFailed", fn() {
        // Act
        let actual_value =
          SimpleQueryNotConnected(TransportRefused(ConnectRefused))
          |> should
          |> map_simple_query_error()

        // Assert
        actual_value
        |> be_equal(
          error.ConnectFailed(ConnectionRefused(host: "db.example", port: 5432)),
        )
        |> or_fail_with(
          "Expected ConnectFailed(ConnectionRefused) for db.example on port 5432",
        )
      }),
      unit.it("an unwritable simple query is RequestNotWritable", fn() {
        // Act
        let actual_value =
          SimpleQueryUnencodable(message.ZeroByteInString("query"))
          |> should
          |> map_simple_query_error()

        // Assert
        actual_value
        |> be_equal(RequestNotWritable(error.ZeroByteInString("query")))
        |> or_fail_with(
          "Expected RequestNotWritable(ZeroByteInString(\"query\"))",
        )
      }),
      unit.it("a refused first statement is Server", fn() {
        // Act
        let actual_value =
          SimpleQueryRefused(administrator_shutdown(), Idle)
          |> should
          |> map_simple_query_error()

        // Assert
        actual_value
        |> be_equal(Server(report_to_server_error(administrator_shutdown())))
        |> or_fail_with("Expected the report as a Server reason")
      }),
      unit.it(
        "a COPY statement after two statements is CopyStatementRefused",
        fn() {
          // Act
          let actual_value =
            SimpleQueryCopyRefused([
              insert_outcome(),
              insert_outcome(),
            ])
            |> should
            |> map_simple_query_error()

          // Assert
          actual_value
          |> be_equal(CopyStatementRefused(statements_run: 2))
          |> or_fail_with("Expected CopyStatementRefused(statements_run: 2)")
        },
      ),
      unit.it("a COPY statement is CopyStatementRefused", fn() {
        // Act
        let actual_value =
          SimpleQueryCopyRefused([])
          |> should
          |> map_simple_query_error()

        // Assert
        actual_value
        |> be_equal(CopyStatementRefused(statements_run: 0))
        |> or_fail_with("Expected CopyStatementRefused")
      }),
    ]),
    unit.group("copy errors", [
      unit.it("a connection that has not logged in yet is ConnectFailed", fn() {
        // Act
        let actual_value =
          CopyNotConnected(TransportRefused(ConnectRefused))
          |> should
          |> map_copy_error()

        // Assert
        actual_value
        |> be_equal(
          error.ConnectFailed(ConnectionRefused(host: "db.example", port: 5432)),
        )
        |> or_fail_with(
          "Expected ConnectFailed(ConnectionRefused) for db.example on port 5432",
        )
      }),
      unit.it("an unwritable COPY is RequestNotWritable", fn() {
        // Act
        let actual_value =
          CopyUnencodable(message.ZeroByteInString("query"))
          |> should
          |> map_copy_error()

        // Assert
        actual_value
        |> be_equal(RequestNotWritable(error.ZeroByteInString("query")))
        |> or_fail_with(
          "Expected RequestNotWritable(ZeroByteInString(\"query\"))",
        )
      }),
      unit.it("a refused COPY is Server", fn() {
        // Act
        let actual_value =
          CopyRefused(administrator_shutdown(), Idle)
          |> should
          |> map_copy_error()

        // Assert
        actual_value
        |> be_equal(Server(report_to_server_error(administrator_shutdown())))
        |> or_fail_with("Expected the report as a Server reason")
      }),
    ]),
    unit.group("chunk errors", [
      unit.it("a failed request is its reason", fn() {
        // Act
        let actual_value =
          ChunkFailed(DeadlinePassed(False))
          |> should
          |> map_chunk_error()

        // Assert
        actual_value
        |> be_equal(QueryTimeout(stopped_on_server: False))
        |> or_fail_with("Expected QueryTimeout")
      }),
      unit.it("a refused chunk is Server", fn() {
        // Act
        let actual_value =
          ChunkRefused(administrator_shutdown(), Idle)
          |> should
          |> map_chunk_error()

        // Assert
        actual_value
        |> be_equal(Server(report_to_server_error(administrator_shutdown())))
        |> or_fail_with("Expected the report as a Server reason")
      }),
    ]),
    unit.group("connection state errors", [
      unit.it("a process that is gone is ConnectionProcessDown", fn() {
        // Act
        let actual_value =
          ProcessGone
          |> should
          |> map_connection_state_error()

        // Assert
        actual_value
        |> be_equal(error.ConnectionProcessDown)
        |> or_fail_with("Expected ConnectionProcessDown")
      }),
      unit.it("no answer in time is QueryTimeout", fn() {
        // Act
        let actual_value =
          NoAnswerInTime
          |> should
          |> map_connection_state_error()

        // Assert
        actual_value
        |> be_equal(QueryTimeout(stopped_on_server: False))
        |> or_fail_with("Expected QueryTimeout")
      }),
    ]),
    unit.group("protocol errors", [
      unit.it("UnknownMessageType(33) is UndecodableServerMessage", fn() {
        // Act
        let actual_value =
          undecodable_message(message.UnknownMessageType(33))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UndecodableServerMessage(error.UnknownMessageType(33)))
        |> or_fail_with(
          "Expected UndecodableServerMessage(UnknownMessageType(33))",
        )
      }),
      unit.it("InvalidMessageLength(68, 2) is UndecodableServerMessage", fn() {
        // Act
        let actual_value =
          undecodable_message(message.InvalidMessageLength(68, 2))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UndecodableServerMessage(error.InvalidMessageLength(68, 2)))
        |> or_fail_with(
          "Expected UndecodableServerMessage(InvalidMessageLength(68, 2))",
        )
      }),
      unit.it("InvalidMessageBody(68) is UndecodableServerMessage", fn() {
        // Act
        let actual_value =
          undecodable_message(message.InvalidMessageBody(68))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UndecodableServerMessage(error.InvalidMessageBody(68)))
        |> or_fail_with(
          "Expected UndecodableServerMessage(InvalidMessageBody(68))",
        )
      }),
      unit.it("InvalidUtf8(84) is UndecodableServerMessage", fn() {
        // Act
        let actual_value =
          undecodable_message(message.InvalidUtf8(84))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UndecodableServerMessage(error.InvalidUtf8(84)))
        |> or_fail_with("Expected UndecodableServerMessage(InvalidUtf8(84))")
      }),
      unit.it(
        "UnknownAuthenticationRequest(99) is UndecodableServerMessage",
        fn() {
          // Act
          let actual_value =
            undecodable_message(message.UnknownAuthenticationRequest(99))
            |> should
            |> map_request_failure()

          // Assert
          actual_value
          |> be_equal(
            UndecodableServerMessage(error.UnknownAuthenticationRequest(99)),
          )
          |> or_fail_with(
            "Expected UndecodableServerMessage(UnknownAuthenticationRequest(99))",
          )
        },
      ),
      unit.it("UnknownTransactionStatus(88) is UndecodableServerMessage", fn() {
        // Act
        let actual_value =
          undecodable_message(message.UnknownTransactionStatus(88))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(
          UndecodableServerMessage(error.UnknownTransactionStatus(88)),
        )
        |> or_fail_with(
          "Expected UndecodableServerMessage(UnknownTransactionStatus(88))",
        )
      }),
      unit.it("UnknownFormatCode(84, 2) is UndecodableServerMessage", fn() {
        // Act
        let actual_value =
          undecodable_message(message.UnknownFormatCode(84, 2))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UndecodableServerMessage(error.UnknownFormatCode(84, 2)))
        |> or_fail_with(
          "Expected UndecodableServerMessage(UnknownFormatCode(84, 2))",
        )
      }),
      unit.it("InvalidSecretKeyLength(2) is UndecodableServerMessage", fn() {
        // Act
        let actual_value =
          undecodable_message(message.InvalidSecretKeyLength(2))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UndecodableServerMessage(error.InvalidSecretKeyLength(2)))
        |> or_fail_with(
          "Expected UndecodableServerMessage(InvalidSecretKeyLength(2))",
        )
      }),
      unit.it("MissingReportField(69, 67) is UndecodableServerMessage", fn() {
        // Act
        let actual_value =
          undecodable_message(message.MissingReportField(69, 67))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UndecodableServerMessage(error.MissingReportField(69, 67)))
        |> or_fail_with(
          "Expected UndecodableServerMessage(MissingReportField(69, 67))",
        )
      }),
      unit.it(
        "InvalidReportNumber(69, 80, \"x\") is UndecodableServerMessage",
        fn() {
          // Act
          let actual_value =
            undecodable_message(message.InvalidReportNumber(69, 80, "x"))
            |> should
            |> map_request_failure()

          // Assert
          actual_value
          |> be_equal(
            UndecodableServerMessage(error.InvalidReportNumber(69, 80, "x")),
          )
          |> or_fail_with(
            "Expected UndecodableServerMessage(InvalidReportNumber(69, 80, \"x\"))",
          )
        },
      ),
    ]),
    unit.group("backend messages", [
      unit.it("AuthenticationOk is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.AuthenticationOk)
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.AuthenticationOk,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: AuthenticationOk, step: ReadingExecuteRows)",
        )
      }),
      unit.it("AuthenticationKerberosV5 is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.AuthenticationKerberosV5)
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.AuthenticationKerberosV5,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: AuthenticationKerberosV5, step: ReadingExecuteRows)",
        )
      }),
      unit.it(
        "AuthenticationCleartextPassword is UnexpectedServerMessage",
        fn() {
          // Act
          let actual_value =
            unexpected_message(message.AuthenticationCleartextPassword)
            |> should
            |> map_request_failure()

          // Assert
          actual_value
          |> be_equal(UnexpectedServerMessage(
            message: error.AuthenticationCleartextPassword,
            step: error.ReadingExecuteRows,
          ))
          |> or_fail_with(
            "Expected UnexpectedServerMessage(message: AuthenticationCleartextPassword, step: ReadingExecuteRows)",
          )
        },
      ),
      unit.it("AuthenticationMd5Password is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.AuthenticationMd5Password(<<1, 2, 3, 4>>))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.AuthenticationMd5Password,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: AuthenticationMd5Password, step: ReadingExecuteRows)",
        )
      }),
      unit.it("AuthenticationGss is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.AuthenticationGss)
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.AuthenticationGss,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: AuthenticationGss, step: ReadingExecuteRows)",
        )
      }),
      unit.it("AuthenticationGssContinue is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.AuthenticationGssContinue(<<>>))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.AuthenticationGssContinue,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: AuthenticationGssContinue, step: ReadingExecuteRows)",
        )
      }),
      unit.it("AuthenticationSspi is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.AuthenticationSspi)
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.AuthenticationSspi,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: AuthenticationSspi, step: ReadingExecuteRows)",
        )
      }),
      unit.it("AuthenticationSasl is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.AuthenticationSasl(["SCRAM-SHA-256"]))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.AuthenticationSasl,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: AuthenticationSasl, step: ReadingExecuteRows)",
        )
      }),
      unit.it("AuthenticationSaslContinue is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.AuthenticationSaslContinue(<<>>))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.AuthenticationSaslContinue,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: AuthenticationSaslContinue, step: ReadingExecuteRows)",
        )
      }),
      unit.it("AuthenticationSaslFinal is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.AuthenticationSaslFinal(<<>>))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.AuthenticationSaslFinal,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: AuthenticationSaslFinal, step: ReadingExecuteRows)",
        )
      }),
      unit.it("BackendKeyData is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.BackendKeyData(1, <<1, 2, 3, 4>>))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.BackendKeyData,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: BackendKeyData, step: ReadingExecuteRows)",
        )
      }),
      unit.it("BindComplete is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.BindComplete)
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.BindComplete,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: BindComplete, step: ReadingExecuteRows)",
        )
      }),
      unit.it("CloseComplete is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.CloseComplete)
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.CloseComplete,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: CloseComplete, step: ReadingExecuteRows)",
        )
      }),
      unit.it("CommandComplete is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.CommandComplete("SELECT 1"))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.CommandComplete,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: CommandComplete, step: ReadingExecuteRows)",
        )
      }),
      unit.it("CopyData is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(CopyDataFromServer(<<>>))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: CopyData,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: CopyData, step: ReadingExecuteRows)",
        )
      }),
      unit.it("CopyDone is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(CopyDoneFromServer)
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: CopyDone,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: CopyDone, step: ReadingExecuteRows)",
        )
      }),
      unit.it("CopyInResponse is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.CopyInResponse(BinaryFormat, []))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.CopyInResponse,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: CopyInResponse, step: ReadingExecuteRows)",
        )
      }),
      unit.it("CopyOutResponse is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.CopyOutResponse(BinaryFormat, []))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.CopyOutResponse,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: CopyOutResponse, step: ReadingExecuteRows)",
        )
      }),
      unit.it("CopyBothResponse is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.CopyBothResponse(BinaryFormat, []))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.CopyBothResponse,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: CopyBothResponse, step: ReadingExecuteRows)",
        )
      }),
      unit.it("DataRow is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.DataRow([]))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.DataRow,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: DataRow, step: ReadingExecuteRows)",
        )
      }),
      unit.it("EmptyQueryResponse is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.EmptyQueryResponse)
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.EmptyQueryResponse,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: EmptyQueryResponse, step: ReadingExecuteRows)",
        )
      }),
      unit.it("ErrorResponse is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.ErrorResponse(administrator_shutdown()))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.ErrorResponse,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: ErrorResponse, step: ReadingExecuteRows)",
        )
      }),
      unit.it("FunctionCallResponse is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.FunctionCallResponse(None))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.FunctionCallResponse,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: FunctionCallResponse, step: ReadingExecuteRows)",
        )
      }),
      unit.it("NegotiateProtocolVersion is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.NegotiateProtocolVersion(3, 196_608, []))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.NegotiateProtocolVersion,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NegotiateProtocolVersion, step: ReadingExecuteRows)",
        )
      }),
      unit.it("NoData is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.NoData)
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.NoData,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: ReadingExecuteRows)",
        )
      }),
      unit.it("NoticeResponse is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.NoticeResponse(administrator_shutdown()))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.NoticeResponse,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoticeResponse, step: ReadingExecuteRows)",
        )
      }),
      unit.it("NotificationResponse is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.NotificationResponse(1, "jobs", ""))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.NotificationResponse,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NotificationResponse, step: ReadingExecuteRows)",
        )
      }),
      unit.it("ParameterDescription is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(ParameterDescriptions([]))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: ParameterDescription,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: ParameterDescription, step: ReadingExecuteRows)",
        )
      }),
      unit.it("ParameterStatus is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.ParameterStatus("TimeZone", "UTC"))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.ParameterStatus,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: ParameterStatus, step: ReadingExecuteRows)",
        )
      }),
      unit.it("ParseComplete is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.ParseComplete)
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.ParseComplete,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: ParseComplete, step: ReadingExecuteRows)",
        )
      }),
      unit.it("PortalSuspended is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.PortalSuspended)
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.PortalSuspended,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: PortalSuspended, step: ReadingExecuteRows)",
        )
      }),
      unit.it("ReadyForQuery is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.ReadyForQuery(Idle))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.ReadyForQuery,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: ReadyForQuery, step: ReadingExecuteRows)",
        )
      }),
      unit.it("RowDescription is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          unexpected_message(message.RowDescription([]))
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.RowDescription,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: RowDescription, step: ReadingExecuteRows)",
        )
      }),
    ]),
    unit.group("protocol phases", [
      unit.it("AwaitingParseComplete is the step", fn() {
        // Act
        let actual_value =
          unexpected_message_in_phase(query_step.AwaitingParseComplete)
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.NoData,
          step: error.AwaitingParseComplete,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: AwaitingParseComplete)",
        )
      }),
      unit.it("AwaitingParameterDescription is the step", fn() {
        // Act
        let actual_value =
          unexpected_message_in_phase(query_step.AwaitingParameterDescription)
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.NoData,
          step: error.AwaitingParameterDescription,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: AwaitingParameterDescription)",
        )
      }),
      unit.it("AwaitingStatementColumns is the step", fn() {
        // Act
        let actual_value =
          unexpected_message_in_phase(query_step.AwaitingStatementColumns)
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.NoData,
          step: error.AwaitingStatementColumns,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: AwaitingStatementColumns)",
        )
      }),
      unit.it("AwaitingBindComplete is the step", fn() {
        // Act
        let actual_value =
          unexpected_message_in_phase(query_step.AwaitingBindComplete)
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.NoData,
          step: error.AwaitingBindComplete,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: AwaitingBindComplete)",
        )
      }),
      unit.it("AwaitingPortalColumns is the step", fn() {
        // Act
        let actual_value =
          unexpected_message_in_phase(query_step.AwaitingPortalColumns)
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.NoData,
          step: error.AwaitingPortalColumns,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: AwaitingPortalColumns)",
        )
      }),
      unit.it("ReadingExecuteRows is the step", fn() {
        // Act
        let actual_value =
          unexpected_message_in_phase(query_step.ReadingExecuteRows)
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.NoData,
          step: error.ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: ReadingExecuteRows)",
        )
      }),
      unit.it("AwaitingStatementResult is the step", fn() {
        // Act
        let actual_value =
          unexpected_message_in_phase(query_step.AwaitingStatementResult)
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.NoData,
          step: error.AwaitingStatementResult,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: AwaitingStatementResult)",
        )
      }),
      unit.it("ReadingSqlRows is the step", fn() {
        // Act
        let actual_value =
          unexpected_message_in_phase(ReadingSimpleQueryRows)
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.NoData,
          step: ReadingSqlRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: ReadingSqlRows)",
        )
      }),
      unit.it("ReadingCopyOut is the step", fn() {
        // Act
        let actual_value =
          unexpected_message_in_phase(query_step.ReadingCopyOut)
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.NoData,
          step: error.ReadingCopyOut,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: ReadingCopyOut)",
        )
      }),
      unit.it("AwaitingCopyComplete is the step", fn() {
        // Act
        let actual_value =
          unexpected_message_in_phase(query_step.AwaitingCopyComplete)
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.NoData,
          step: error.AwaitingCopyComplete,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: AwaitingCopyComplete)",
        )
      }),
      unit.it("AwaitingReadyForQuery is the step", fn() {
        // Act
        let actual_value =
          unexpected_message_in_phase(query_step.AwaitingReadyForQuery)
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.NoData,
          step: error.AwaitingReadyForQuery,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: AwaitingReadyForQuery)",
        )
      }),
      unit.it("AwaitingReadyForQueryAfterError is the step", fn() {
        // Act
        let actual_value =
          unexpected_message_in_phase(
            query_step.AwaitingReadyForQueryAfterError,
          )
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.NoData,
          step: error.AwaitingReadyForQueryAfterError,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: AwaitingReadyForQueryAfterError)",
        )
      }),
      unit.it("AwaitingCloseComplete is the step", fn() {
        // Act
        let actual_value =
          unexpected_message_in_phase(query_step.AwaitingCloseComplete)
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.NoData,
          step: error.AwaitingCloseComplete,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: AwaitingCloseComplete)",
        )
      }),
      unit.it("CopyingIn is the step", fn() {
        // Act
        let actual_value =
          unexpected_message_in_phase(query_step.CopyingIn)
          |> should
          |> map_request_failure()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.NoData,
          step: error.CopyingIn,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: CopyingIn)",
        )
      }),
    ]),
    unit.group("encode errors", [
      unit.it("ZeroByteInString(\"query\") is RequestNotWritable", fn() {
        // Act
        let actual_value =
          RunUnencodable(message.ZeroByteInString("query"))
          |> should
          |> map_run_error()

        // Assert
        actual_value
        |> be_equal(RequestNotWritable(error.ZeroByteInString("query")))
        |> or_fail_with(
          "Expected RequestNotWritable(ZeroByteInString(\"query\"))",
        )
      }),
      unit.it("TooManyItems(\"parameters\", 70000) is RequestNotWritable", fn() {
        // Act
        let actual_value =
          RunUnencodable(message.TooManyItems("parameters", 70_000))
          |> should
          |> map_run_error()

        // Assert
        actual_value
        |> be_equal(
          RequestNotWritable(error.TooManyItems("parameters", 70_000)),
        )
        |> or_fail_with(
          "Expected RequestNotWritable(TooManyItems(\"parameters\", 70000))",
        )
      }),
      unit.it("NumberOutOfRange(\"type OID\", -1) is RequestNotWritable", fn() {
        // Act
        let actual_value =
          RunUnencodable(message.NumberOutOfRange("type OID", -1))
          |> should
          |> map_run_error()

        // Assert
        actual_value
        |> be_equal(RequestNotWritable(error.NumberOutOfRange("type OID", -1)))
        |> or_fail_with(
          "Expected RequestNotWritable(NumberOutOfRange(\"type OID\", -1))",
        )
      }),
      unit.it("SecretKeyLengthOutOfRange(2) is RequestNotWritable", fn() {
        // Act
        let actual_value =
          RunUnencodable(message.SecretKeyLengthOutOfRange(2))
          |> should
          |> map_run_error()

        // Assert
        actual_value
        |> be_equal(RequestNotWritable(error.SecretKeyLengthOutOfRange(2)))
        |> or_fail_with(
          "Expected RequestNotWritable(SecretKeyLengthOutOfRange(2))",
        )
      }),
      unit.it("MessageTooLong(5000000000) is RequestNotWritable", fn() {
        // Act
        let actual_value =
          RunUnencodable(message.MessageTooLong(5_000_000_000))
          |> should
          |> map_run_error()

        // Assert
        actual_value
        |> be_equal(RequestNotWritable(error.MessageTooLong(5_000_000_000)))
        |> or_fail_with(
          "Expected RequestNotWritable(MessageTooLong(5000000000))",
        )
      }),
    ]),
    unit.group("catalog errors", [
      unit.it("UnknownType(90000) maps", fn() {
        // Act
        let actual_value =
          catalog.UnknownType(90_000)
          |> should
          |> map_catalog_error()

        // Assert
        actual_value
        |> be_equal(error.UnknownType(90_000))
        |> or_fail_with("Expected UnknownType(90000)")
      }),
      unit.it(
        "LoadFailed(FixedStatementFailed(DeadlinePassed(False))) maps",
        fn() {
          // Act
          let actual_value =
            LoadFailed(FixedStatementFailed(DeadlinePassed(False)))
            |> should
            |> map_catalog_error()

          // Assert
          actual_value
          |> be_equal(QueryTimeout(stopped_on_server: False))
          |> or_fail_with("Expected QueryTimeout(stopped_on_server: False)")
        },
      ),
      unit.it(
        "LoadFailed(FixedStatementNotConnected(TransportRefused(ConnectRefused))) maps",
        fn() {
          // Act
          let actual_value =
            LoadFailed(
              FixedStatementNotConnected(TransportRefused(ConnectRefused)),
            )
            |> should
            |> map_catalog_error()

          // Assert
          actual_value
          |> be_equal(
            error.ConnectFailed(ConnectionRefused(
              host: "db.example",
              port: 5432,
            )),
          )
          |> or_fail_with(
            "Expected ConnectFailed(ConnectionRefused) for db.example on port 5432",
          )
        },
      ),
      unit.it("LoadFailed(FixedStatementRefused(report, Idle)) maps", fn() {
        // Act
        let actual_value =
          LoadFailed(FixedStatementRefused(administrator_shutdown(), Idle))
          |> should
          |> map_catalog_error()

        // Assert
        actual_value
        |> be_equal(Server(report_to_server_error(administrator_shutdown())))
        |> or_fail_with("Expected the report as a Server reason")
      }),
      unit.it("LoadFailed(FixedStatementAnswerUnexpected) maps", fn() {
        // Act
        let actual_value =
          LoadFailed(FixedStatementAnswerUnexpected)
          |> should
          |> map_catalog_error()

        // Assert
        actual_value
        |> be_equal(error.UnreadableCatalog(UnexpectedCatalogAnswer))
        |> or_fail_with("Expected UnreadableCatalog(UnexpectedCatalogAnswer)")
      }),
      unit.it("CatalogProcessDown maps", fn() {
        // Act
        let actual_value =
          catalog.CatalogProcessDown
          |> should
          |> map_catalog_error()

        // Assert
        actual_value
        |> be_equal(error.CatalogProcessDown)
        |> or_fail_with("Expected CatalogProcessDown")
      }),
      unit.it("UnreadableCatalog(UnreadableRow([Text(\"x\")])) maps", fn() {
        // Act
        let actual_value =
          catalog.UnreadableCatalog(
            catalog_table.UnreadableRow([Text(<<"x">>)]),
          )
          |> should
          |> map_catalog_error()

        // Assert
        actual_value
        |> be_equal(
          error.UnreadableCatalog(error.UnreadableRow([Text(<<"x">>)])),
        )
        |> or_fail_with(
          "Expected UnreadableCatalog(UnreadableRow([Text(<<\"x\">>)]))",
        )
      }),
      unit.it("UnreadableCatalog(UnknownTypeKind(90000, \"x\")) maps", fn() {
        // Act
        let actual_value =
          catalog.UnreadableCatalog(catalog_table.UnknownTypeKind(90_000, "x"))
          |> should
          |> map_catalog_error()

        // Assert
        actual_value
        |> be_equal(error.UnreadableCatalog(error.UnknownTypeKind(90_000, "x")))
        |> or_fail_with(
          "Expected UnreadableCatalog(UnknownTypeKind(90000, \"x\"))",
        )
      }),
      unit.it("UnreadableCatalog(MissingPart(90000, 90001)) maps", fn() {
        // Act
        let actual_value =
          catalog.UnreadableCatalog(catalog_table.MissingPart(90_000, 90_001))
          |> should
          |> map_catalog_error()

        // Assert
        actual_value
        |> be_equal(error.UnreadableCatalog(error.MissingPart(90_000, 90_001)))
        |> or_fail_with("Expected UnreadableCatalog(MissingPart(90000, 90001))")
      }),
      unit.it("UnreadableCatalog(CircularDomain(90000)) maps", fn() {
        // Act
        let actual_value =
          catalog.UnreadableCatalog(catalog_table.CircularDomain(90_000))
          |> should
          |> map_catalog_error()

        // Assert
        actual_value
        |> be_equal(error.UnreadableCatalog(error.CircularDomain(90_000)))
        |> or_fail_with("Expected UnreadableCatalog(CircularDomain(90000))")
      }),
    ]),
    unit.group("checkout errors", [
      unit.it("a checkout timeout", fn() {
        // Act
        let actual_value =
          HoldDeadlinePassed
          |> should
          |> map_checkout_error("db", 5432)

        // Assert
        actual_value
        |> be_equal(NoConnection)
        |> or_fail_with("Expected NoConnection")
      }),
      unit.it("a failed connect", fn() {
        // Act
        let actual_value =
          pool_failure.ConnectFailed(connection_event.SetupTimedOut)
          |> should
          |> map_checkout_error("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.ConnectFailed(error.SetupTimedOut))
        |> or_fail_with("Expected ConnectFailed(SetupTimedOut)")
      }),
      unit.it("a stopped pool", fn() {
        // Act
        let actual_value =
          pool_failure.PoolStopped
          |> should
          |> map_checkout_error("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.PoolStopped)
        |> or_fail_with("Expected PoolStopped")
      }),
      unit.it("a pool with no database", fn() {
        // Act
        let actual_value =
          NoDatabase
          |> should
          |> map_checkout_error("db", 5432)

        // Assert
        actual_value
        |> be_equal(PoolHasNoDatabase)
        |> or_fail_with("Expected PoolHasNoDatabase")
      }),
    ]),
    unit.group("pool start errors", [
      unit.it("an invalid size", fn() {
        // Act
        let actual_value =
          InvalidSize(0)
          |> should
          |> map_pool_start_error()

        // Assert
        actual_value
        |> be_equal(InvalidConfig(InvalidPoolSize(0)))
        |> or_fail_with("Expected InvalidConfig(InvalidPoolSize(0))")
      }),
      unit.it("an invalid health check interval", fn() {
        // Act
        let actual_value =
          pool_failure.InvalidHealthCheckInterval(0)
          |> should
          |> map_pool_start_error()

        // Assert
        actual_value
        |> be_equal(InvalidConfig(error.InvalidHealthCheckInterval(0)))
        |> or_fail_with("Expected InvalidConfig(InvalidHealthCheckInterval(0))")
      }),
      unit.it("an init timeout", fn() {
        // Act
        let actual_value =
          PoolProcessStartFailed(InitTimeout)
          |> should
          |> map_pool_start_error()

        // Assert
        actual_value
        |> be_equal(PoolStartFailed(PoolStartTimedOut))
        |> or_fail_with("Expected PoolStartFailed(PoolStartTimedOut)")
      }),
      unit.it("a failed init", fn() {
        // Act
        let actual_value =
          PoolProcessStartFailed(InitFailed("no supervisor"))
          |> should
          |> map_pool_start_error()

        // Assert
        actual_value
        |> be_equal(PoolStartFailed(PoolInitFailed("no supervisor")))
        |> or_fail_with(
          "Expected PoolStartFailed(PoolInitFailed(\"no supervisor\"))",
        )
      }),
      unit.it("a normal exit", fn() {
        // Act
        let actual_value =
          PoolProcessStartFailed(InitExited(Normal))
          |> should
          |> map_pool_start_error()

        // Assert
        actual_value
        |> be_equal(PoolStartFailed(PoolProcessExited("normal")))
        |> or_fail_with(
          "Expected PoolStartFailed(PoolProcessExited(\"normal\"))",
        )
      }),
      unit.it("a kill", fn() {
        // Act
        let actual_value =
          PoolProcessStartFailed(InitExited(Killed))
          |> should
          |> map_pool_start_error()

        // Assert
        actual_value
        |> be_equal(PoolStartFailed(PoolProcessExited("killed")))
        |> or_fail_with(
          "Expected PoolStartFailed(PoolProcessExited(\"killed\"))",
        )
      }),
      unit.it("an abnormal exit", fn() {
        // Act
        let actual_value =
          PoolProcessStartFailed(InitExited(Abnormal(string("boom"))))
          |> should
          |> map_pool_start_error()

        // Assert
        actual_value
        |> be_equal(PoolStartFailed(PoolProcessExited("\"boom\"")))
        |> or_fail_with(
          "Expected PoolStartFailed(PoolProcessExited(\"\\\"boom\\\"\"))",
        )
      }),
    ]),
    unit.group("config errors", [
      unit.it("an invalid host", fn() {
        // Act
        let actual_value =
          transport.InvalidHost("a b")
          |> should
          |> map_address_fault()

        // Assert
        actual_value
        |> be_equal(error.InvalidHost("a b"))
        |> or_fail_with("Expected InvalidHost(\"a b\")")
      }),
      unit.it("an invalid port", fn() {
        // Act
        let actual_value =
          transport.InvalidPort(0)
          |> should
          |> map_address_fault()

        // Assert
        actual_value
        |> be_equal(error.InvalidPort(0))
        |> or_fail_with("Expected InvalidPort(0)")
      }),
      unit.it("an empty user", fn() {
        // Act
        let actual_value =
          login_config.EmptyUser
          |> should
          |> map_login_config_fault()

        // Assert
        actual_value
        |> be_equal(error.EmptyUser)
        |> or_fail_with("Expected EmptyUser")
      }),
      unit.it("a zero byte in the password", fn() {
        // Act
        let actual_value =
          login_config.ZeroByteInPassword
          |> should
          |> map_login_config_fault()

        // Assert
        actual_value
        |> be_equal(error.ZeroByteInPassword)
        |> or_fail_with("Expected ZeroByteInPassword")
      }),
      unit.it("a zero byte in a parameter", fn() {
        // Act
        let actual_value =
          login_config.ZeroByteInParameter("a")
          |> should
          |> map_login_config_fault()

        // Assert
        actual_value
        |> be_equal(error.ZeroByteInParameter("a"))
        |> or_fail_with("Expected ZeroByteInParameter(\"a\")")
      }),
      unit.it("an empty parameter name", fn() {
        // Act
        let actual_value =
          login_config.EmptyParameterName
          |> should
          |> map_login_config_fault()

        // Assert
        actual_value
        |> be_equal(error.EmptyParameterName)
        |> or_fail_with("Expected EmptyParameterName")
      }),
      unit.it("a duplicate parameter", fn() {
        // Act
        let actual_value =
          login_config.DuplicateParameter("a")
          |> should
          |> map_login_config_fault()

        // Assert
        actual_value
        |> be_equal(error.DuplicateParameter("a"))
        |> or_fail_with("Expected DuplicateParameter(\"a\")")
      }),
      unit.it("a startup message that is too long", fn() {
        // Act
        let actual_value =
          login_config.StartupMessageTooLong(2_147_483_648)
          |> should
          |> map_login_config_fault()

        // Assert
        actual_value
        |> be_equal(error.StartupMessageTooLong(2_147_483_648))
        |> or_fail_with("Expected StartupMessageTooLong(2147483648)")
      }),
      unit.it("an encoding other than UTF-8", fn() {
        // Act
        let actual_value =
          login_config.UnsupportedClientEncoding("LATIN1")
          |> should
          |> map_login_config_fault()

        // Assert
        actual_value
        |> be_equal(error.UnsupportedClientEncoding("LATIN1"))
        |> or_fail_with("Expected UnsupportedClientEncoding(\"LATIN1\")")
      }),
    ]),
    unit.group("connect errors", [
      unit.it("a refused connect", fn() {
        // Act
        let actual_value =
          TransportRefused(ConnectRefused)
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(ConnectionRefused("db", 5432))
        |> or_fail_with("Expected ConnectionRefused(\"db\", 5432)")
      }),
      unit.it("a connect timeout", fn() {
        // Act
        let actual_value =
          TransportRefused(transport.ConnectTimedOut)
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.ConnectTimedOut("db", 5432))
        |> or_fail_with("Expected ConnectTimedOut(\"db\", 5432)")
      }),
      unit.it("a failed DNS lookup", fn() {
        // Act
        let actual_value =
          TransportRefused(DnsLookupFailed("db.example"))
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(HostNotFound("db.example"))
        |> or_fail_with("Expected HostNotFound(\"db.example\")")
      }),
      unit.it("a failed TLS handshake", fn() {
        // Act
        let actual_value =
          TransportRefused(transport.TlsFailed(transport.UnknownAuthority))
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.TlsFailed(error.UnknownAuthority))
        |> or_fail_with("Expected TlsFailed(UnknownAuthority)")
      }),
      unit.it("a server with no TLS", fn() {
        // Act
        let actual_value =
          TransportRefused(ServerRefusedTls)
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.TlsFailed(ServerHasNoTls))
        |> or_fail_with("Expected TlsFailed(ServerHasNoTls)")
      }),
      unit.it("a TLS request answered with an error", fn() {
        // Act
        let actual_value =
          TransportRefused(transport.TlsRequestAnsweredWithError)
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.TlsFailed(error.TlsRequestAnsweredWithError))
        |> or_fail_with("Expected TlsFailed(TlsRequestAnsweredWithError)")
      }),
      unit.it("an unexpected TLS answer", fn() {
        // Act
        let actual_value =
          TransportRefused(transport.UnexpectedTlsAnswer(88))
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.TlsFailed(error.UnexpectedTlsAnswer(88)))
        |> or_fail_with("Expected TlsFailed(UnexpectedTlsAnswer(88))")
      }),
      unit.it("bytes before TLS", fn() {
        // Act
        let actual_value =
          TransportRefused(BytesBeforeTls)
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.TlsFailed(BytesBeforeTlsHandshake))
        |> or_fail_with("Expected TlsFailed(BytesBeforeTlsHandshake)")
      }),
      unit.it("a server that closed the connect", fn() {
        // Act
        let actual_value =
          TransportRefused(transport.ConnectClosed)
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.ConnectClosed("db", 5432))
        |> or_fail_with("Expected ConnectClosed(\"db\", 5432)")
      }),
      unit.it("a reset of the connect", fn() {
        // Act
        let actual_value =
          TransportRefused(transport.ConnectReset)
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.ConnectReset("db", 5432))
        |> or_fail_with("Expected ConnectReset(\"db\", 5432)")
      }),
      unit.it("a socket that failed during the login", fn() {
        // Act
        let actual_value =
          LoginSocketFailed(SocketClosed)
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(ConnectionBroke(ClosedByServer))
        |> or_fail_with("Expected ConnectionBroke(ClosedByServer)")
      }),
      unit.it("a send timeout during the login", fn() {
        // Act
        let actual_value =
          connection_event.LoginSendFailed(transport.SendTimedOut)
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.LoginSendFailed(error.SendTimedOut))
        |> or_fail_with("Expected LoginSendFailed(SendTimedOut)")
      }),
      unit.it("an error of the operating system", fn() {
        // Act
        let actual_value =
          TransportRefused(ConnectUnlisted("ehostunreach"))
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(OsRefused(Ehostunreach))
        |> or_fail_with("Expected OsRefused(Ehostunreach)")
      }),
      unit.it("a failed send during the login", fn() {
        // Act
        let actual_value =
          connection_event.LoginSendFailed(SendFailed(ConnectionReset))
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.LoginSendFailed(Reset))
        |> or_fail_with("Expected LoginSendFailed(Reset)")
      }),
      unit.it("channel binding with no TLS", fn() {
        // Act
        let actual_value =
          LoginRequiresTls
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(ChannelBindingRequiresTls)
        |> or_fail_with("Expected ChannelBindingRequiresTls")
      }),
      unit.it("a host name mismatch", fn() {
        // Act
        let actual_value =
          TransportRefused(transport.TlsFailed(HostNameMismatch))
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.TlsFailed(CertificateHostMismatch))
        |> or_fail_with("Expected TlsFailed(CertificateHostMismatch)")
      }),
      unit.it("an expired certificate", fn() {
        // Act
        let actual_value =
          TransportRefused(transport.TlsFailed(transport.CertificateExpired))
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.TlsFailed(error.CertificateExpired))
        |> or_fail_with("Expected TlsFailed(CertificateExpired)")
      }),
      unit.it("an unreadable authority file", fn() {
        // Act
        let actual_value =
          TransportRefused(
            transport.TlsFailed(transport.AuthorityFileUnreadable(
              "ca.pem",
              "enoent",
            )),
          )
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(
          error.TlsFailed(error.AuthorityFileUnreadable("ca.pem", "enoent")),
        )
        |> or_fail_with(
          "Expected TlsFailed(AuthorityFileUnreadable(\"ca.pem\", \"enoent\"))",
        )
      }),
      unit.it("an empty authority file", fn() {
        // Act
        let actual_value =
          TransportRefused(
            transport.TlsFailed(transport.AuthorityFileEmpty("ca.pem")),
          )
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.TlsFailed(error.AuthorityFileEmpty("ca.pem")))
        |> or_fail_with("Expected TlsFailed(AuthorityFileEmpty(\"ca.pem\"))")
      }),
      unit.it("another TLS failure", fn() {
        // Act
        let actual_value =
          TransportRefused(
            transport.TlsFailed(OtherTlsFailure("handshake_failure")),
          )
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.TlsFailed(TlsAlert("handshake_failure")))
        |> or_fail_with("Expected TlsFailed(TlsAlert(\"handshake_failure\"))")
      }),
      unit.it("an undecodable login message", fn() {
        // Act
        let actual_value =
          LoginUndecodable(message.UnknownMessageType(1))
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(UndecodableLoginMessage(error.UnknownMessageType(1)))
        |> or_fail_with(
          "Expected UndecodableLoginMessage(UnknownMessageType(1))",
        )
      }),
      unit.it("a setup timeout", fn() {
        // Act
        let actual_value =
          connection_event.SetupTimedOut
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.SetupTimedOut)
        |> or_fail_with("Expected SetupTimedOut")
      }),
      unit.it("an exit during the setup", fn() {
        // Act
        let actual_value =
          SetupExited
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(SetupProcessExited)
        |> or_fail_with("Expected SetupProcessExited")
      }),
    ]),
    unit.group("login errors", [
      unit.it("a refused login", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(
            ServerRejectedLogin(administrator_shutdown()),
          )
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(
          error.LoginRefused(report_to_server_error(administrator_shutdown())),
        )
        |> or_fail_with(
          "Expected LoginRefused(server_error_from_report(report()))",
        )
      }),
      unit.it("an unexpected login message", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(UnexpectedMessage(message.NoData))
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(UnexpectedLoginMessage(error.NoData))
        |> or_fail_with("Expected UnexpectedLoginMessage(NoData)")
      }),
      unit.it("an unsupported trust login", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(login.UnsupportedLoginMethod(TrustLogin))
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.UnsupportedLoginMethod("trust"))
        |> or_fail_with("Expected UnsupportedLoginMethod(\"trust\")")
      }),
      unit.it("an unsupported cleartext login", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(login.UnsupportedLoginMethod(
            CleartextLogin,
          ))
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.UnsupportedLoginMethod("cleartext password"))
        |> or_fail_with(
          "Expected UnsupportedLoginMethod(\"cleartext password\")",
        )
      }),
      unit.it("an unsupported SCRAM mechanism", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(
            login.UnsupportedLoginMethod(ScramLogin("SCRAM-SHA-1")),
          )
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.UnsupportedLoginMethod("SCRAM-SHA-1"))
        |> or_fail_with("Expected UnsupportedLoginMethod(\"SCRAM-SHA-1\")")
      }),
      unit.it("an unsupported SASL login", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(
            login.UnsupportedLoginMethod(SaslLogin(["A", "B"])),
          )
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.UnsupportedLoginMethod("SASL (A, B)"))
        |> or_fail_with("Expected UnsupportedLoginMethod(\"SASL (A, B)\")")
      }),
      unit.it("an unsupported Kerberos login", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(login.UnsupportedLoginMethod(
            KerberosV5Login,
          ))
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.UnsupportedLoginMethod("Kerberos V5"))
        |> or_fail_with("Expected UnsupportedLoginMethod(\"Kerberos V5\")")
      }),
      unit.it("an unsupported GSSAPI login", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(login.UnsupportedLoginMethod(GssLogin))
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.UnsupportedLoginMethod("GSSAPI"))
        |> or_fail_with("Expected UnsupportedLoginMethod(\"GSSAPI\")")
      }),
      unit.it("an unsupported SSPI login", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(login.UnsupportedLoginMethod(SspiLogin))
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.UnsupportedLoginMethod("SSPI"))
        |> or_fail_with("Expected UnsupportedLoginMethod(\"SSPI\")")
      }),
      unit.it("a missing password", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(login.PasswordRequired(Md5Login))
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.PasswordRequired("MD5"))
        |> or_fail_with("Expected PasswordRequired(\"MD5\")")
      }),
      unit.it("a password with a zero byte", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(login.PasswordHasZeroByte)
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.PasswordHasZeroByte)
        |> or_fail_with("Expected PasswordHasZeroByte")
      }),
      unit.it("channel binding not offered", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(login.ChannelBindingNotOffered(Md5Login))
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.ChannelBindingNotOffered("MD5"))
        |> or_fail_with("Expected ChannelBindingNotOffered(\"MD5\")")
      }),
      unit.it("channel binding offered with no TLS", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(login.ChannelBindingOfferedWithoutTls)
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.ChannelBindingOfferedWithoutTls)
        |> or_fail_with("Expected ChannelBindingOfferedWithoutTls")
      }),
      unit.it("an invalid certificate", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(login.CertificateHashFailed(
            channel_binding.InvalidCertificate,
          ))
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.CertificateHashFailed(error.InvalidCertificate))
        |> or_fail_with("Expected CertificateHashFailed(InvalidCertificate)")
      }),
      unit.it("an unsupported signature algorithm", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(
            login.CertificateHashFailed(
              channel_binding.UnsupportedSignatureAlgorithm([1, 3, 101, 112]),
            ),
          )
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(
          error.CertificateHashFailed(
            error.UnsupportedSignatureAlgorithm([1, 3, 101, 112]),
          ),
        )
        |> or_fail_with(
          "Expected CertificateHashFailed(UnsupportedSignatureAlgorithm([1, 3, 101, 112]))",
        )
      }),
      unit.it("an unsupported protocol version", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(login.UnsupportedProtocolVersion(3, 9))
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.UnsupportedProtocolVersion(3, 9))
        |> or_fail_with("Expected UnsupportedProtocolVersion(3, 9)")
      }),
      unit.it("an invalid server-first-message", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(
            ScramServerFirstFailed(scram.InvalidServerFirstMessage(<<"x">>)),
          )
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(ScramFailed(error.InvalidServerFirstMessage(<<"x">>)))
        |> or_fail_with(
          "Expected ScramFailed(InvalidServerFirstMessage(<<\"x\">>))",
        )
      }),
      unit.it("a mandatory extension", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(
            ScramServerFirstFailed(scram.MandatoryExtension("m")),
          )
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(ScramFailed(error.MandatoryExtension("m")))
        |> or_fail_with("Expected ScramFailed(MandatoryExtension(\"m\"))")
      }),
      unit.it("a server nonce that is too long", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(
            ScramServerFirstFailed(scram.ServerNonceTooLong(5000)),
          )
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(ScramFailed(error.ServerNonceTooLong(5000)))
        |> or_fail_with("Expected ScramFailed(ServerNonceTooLong(5000))")
      }),
      unit.it("a password that is too long", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(login.PasswordTooLong(5000))
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(error.PasswordTooLong(5000))
        |> or_fail_with("Expected PasswordTooLong(5000)")
      }),
      unit.it("a nonce mismatch", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(
            ScramServerFirstFailed(scram.ServerNonceMismatch("abc")),
          )
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(ScramFailed(error.ServerNonceMismatch("abc")))
        |> or_fail_with("Expected ScramFailed(ServerNonceMismatch(\"abc\"))")
      }),
      unit.it("an invalid salt", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(
            ScramServerFirstFailed(scram.InvalidSalt("!")),
          )
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(ScramFailed(error.InvalidSalt("!")))
        |> or_fail_with("Expected ScramFailed(InvalidSalt(\"!\"))")
      }),
      unit.it("an invalid iteration count", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(
            ScramServerFirstFailed(scram.InvalidIterationCount("0")),
          )
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(ScramFailed(error.InvalidIterationCount("0")))
        |> or_fail_with("Expected ScramFailed(InvalidIterationCount(\"0\"))")
      }),
      unit.it("an invalid server-final-message", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(
            ScramServerFinalFailed(scram.InvalidServerFinalMessage(<<"x">>)),
          )
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(ScramFailed(error.InvalidServerFinalMessage(<<"x">>)))
        |> or_fail_with(
          "Expected ScramFailed(InvalidServerFinalMessage(<<\"x\">>))",
        )
      }),
      unit.it("an error of the server", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(
            ScramServerFinalFailed(scram.ServerReportedError("invalid-proof")),
          )
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(ScramFailed(error.ServerReportedError("invalid-proof")))
        |> or_fail_with(
          "Expected ScramFailed(ServerReportedError(\"invalid-proof\"))",
        )
      }),
      unit.it("a signature mismatch", fn() {
        // Act
        let actual_value =
          connection_event.LoginRefused(ScramServerFinalFailed(
            scram.ServerSignatureMismatch,
          ))
          |> should
          |> map_connect_failure("db", 5432)

        // Assert
        actual_value
        |> be_equal(ScramFailed(error.ServerSignatureMismatch))
        |> or_fail_with("Expected ScramFailed(ServerSignatureMismatch)")
      }),
    ]),
  ])
}
