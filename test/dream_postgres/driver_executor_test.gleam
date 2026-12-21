//// Public queries against PostgreSQL 16 to 19 and typed driver failures.
//// Each test that writes rows has its own session and temporary table.

import dream_postgres/codec.{array, int, nullable, numeric, text}
import dream_postgres/config.{
  TimeoutAfter, host, password, set_health_check_interval, set_pool_size,
  set_query_timeout, user,
}
import dream_postgres/error.{
  AuthenticationCleartextPassword, AuthenticationGss, AuthenticationGssContinue,
  AuthenticationKerberosV5, AuthenticationMd5Password, AuthenticationOk,
  AuthenticationSasl, AuthenticationSaslContinue, AuthenticationSaslFinal,
  AuthenticationSspi, AuthorityFileEmpty, AuthorityFileUnreadable,
  AwaitingBindComplete, AwaitingCloseComplete, AwaitingCopyComplete,
  AwaitingParameterDescription, AwaitingParseComplete, AwaitingPortalColumns,
  AwaitingReadyForQuery, AwaitingReadyForQueryAfterError,
  AwaitingStatementColumns, AwaitingStatementResult, BackendKeyData,
  BytesBeforeTlsHandshake, CertificateExpired, CertificateHostMismatch,
  ChannelBindingOfferedWithoutTls, ChannelBindingRequiresTls, CloseComplete,
  ClosedByServer, ColumnCountMismatch, ColumnTypeMismatch, CommandComplete,
  ConnectClosed, ConnectReset, ConnectTimedOut, ConnectionBroke,
  ConnectionRefused, CopyBothResponse, CopyData, CopyDone, CopyInResponse,
  CopyNotRunning, CopyNotStarted, CopyOutResponse, CopyQueryHasParameters,
  CopyStatementRefused, CopyingIn, DataRow, EmptyQueryResponse, EmptyUser,
  ErrorResponse, ErrorSeverity, FunctionCallResponse, HostNotFound,
  InvalidConfig, InvalidHealthCheckInterval, InvalidHost, InvalidIterationCount,
  InvalidMessageBody, InvalidMessageLength, InvalidPoolSize, InvalidPort,
  InvalidReportNumber, InvalidSalt, InvalidSecretKeyLength,
  InvalidServerFinalMessage, InvalidServerFirstMessage, InvalidUtf8,
  MandatoryExtension, MissingReportField, NegotiateProtocolVersion, NoConnection,
  NoData, NotificationResponse, OsError, OsRefused, ParameterDescription,
  ParameterStatus, ParameterTypeMismatch, ParseComplete, PasswordRequired,
  PasswordTooLong, PoolHasNoDatabase, PoolInitFailed, PoolProcessExited,
  PoolStartFailed, PoolStartTimedOut, PortalSuspended, PostgresError,
  QueryTimeout, ReadingCopyOut, ReadingExecuteRows, ReadingSqlRows,
  ReadyForQuery, RequestNotWritable, Reset, RowDescription, ScramFailed, Server,
  ServerHasNoTls, ServerNonceMismatch, ServerNonceTooLong, ServerReportedError,
  ServerSignatureMismatch, SetupProcessExited, SqlStatementFailed,
  StatementChangedDuringRun, TlsAlert, TlsRequestAnsweredWithError, TooManyRows,
  UndecodableLoginMessage, UndecodableServerMessage, UnexpectedCatalogAnswer,
  UnexpectedLoginMessage, UnexpectedNull, UnexpectedServerMessage,
  UnexpectedTlsAnswer, UnknownAuthenticationRequest, UnknownAuthority,
  UnknownFormatCode, UnknownMessageType, UnknownTransactionStatus,
  UnsupportedProtocolVersion, ZeroByteInParameter, ZeroByteInPassword,
}
import dream_postgres/internal/driver/catalog.{LoadFailed}
import dream_postgres/internal/driver/channel_binding
import dream_postgres/internal/driver/connection/event.{
  LoginRequiresTls, ProtocolViolation, ServerStoppedReading, SetupExited,
  SocketFailed, TransportRefused,
} as connection_event
import dream_postgres/internal/driver/connection/outcome as connection_outcome
import dream_postgres/internal/driver/connection/request_failure.{
  AppFailed, ChunkCopyNotRunning, ChunkFailed, ConnectionEnded, CopyFailed,
  CopyNotConnected, CopyUnencodable, DeadlinePassed, FixedStatementFailed,
  FixedStatementNotConnected, NoAnswerInTime, PrepareNotConnected, ProcessGone,
  RunNotConnected, RunStatementChanged, RunUnencodable, SimpleQueryNotConnected,
  SimpleQueryRequestFailed,
} as connection_request_failure

import dream_postgres/internal/driver/deadline.{Unbounded}
import dream_postgres/internal/driver/login.{
  CleartextLogin, Md5Login, ScramLogin, TrustLogin,
}

import dream_postgres/internal/driver/login/login_config
import dream_postgres/internal/driver/message
import dream_postgres/internal/driver/pool/pool_failure.{
  NoDatabase, PoolProcessStartFailed,
}
import dream_postgres/internal/driver/transport.{
  ConnectRefused, ConnectUnlisted, ConnectionReset, OtherTlsFailure, SendFailed,
  SocketClosed,
}
import dream_postgres/internal/query/query_end.{
  EndsAt, NoEnd, get_next_call_deadline, monotonic_milliseconds,
}
import dream_postgres/internal/query/runner.{StatementChanged}
import dream_postgres/posix.{Ehostunreach}
import dream_postgres/query.{
  affected, all, load_optional_row, one, parameter, query, run_sql,
}
import dream_postgres/raw.{StatementDescription, Text}
import dream_postgres/row.{column, row, single}
import dream_postgres/sql_state.{SyntaxError, UniqueViolation}
import dream_test/context.{setup}
import dream_test/matchers.{
  be_equal, be_error, be_none, be_ok, be_some, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit
import dream_test/unit_context.{before_all, describe, group, it}
import driver/fake_server.{
  Answer, Reset as ResetPeer, Tls, start_closing_server, start_fake_server,
}
import driver/proxy.{Portal}
import driver/server_prepare.{describe_on_stopped_connection}
import driver/servers.{first_driver_server}
import fixtures/catalog_peer.{
  circular_domain, invalid_kind, missing_part, rejected_lookup,
}
import fixtures/postgres_failure.{run_refused_query}
import fixtures/protocol_peer.{
  authority_failure, challenge_failure, close_failure, closed_login,
  config_failure, copy_failure, copy_reply, duplicate_reply, execute_failure,
  failed_checkout, final_failure, frame, full_checkout, insert_reply,
  interrupted_checkout, invalid_query, invalid_sql, login_failure, long_password,
  mismatched_host, missing_password, observe_connection, portal_failure,
  prepare_failure, read_notice, refusal, refused_connection, shutdown_reply,
  sql_failure, stalled_login, stopped_checkout, tls_failure, tls_refusal,
  untrusted_connection, write_failure,
}
import fixtures/query_peer.{catalog_rows}
import fixtures/reported_errors.{duplicate_error, shutdown_error}
import fixtures/server_pools.{choose_version, config, start, stop}
import fixtures/server_versions.{group_name}
import gleam/dynamic.{string}
import gleam/erlang/process.{Abnormal, Killed, Normal}
import gleam/list.{map}
import gleam/option.{None, Some}
import gleam/otp/actor.{InitExited, InitFailed, InitTimeout}
import gleam/result.{try}
import gleam/string.{repeat}
import matchers/be_equal_parts.{be_equal_parts}
import matchers/have_cause.{have_cause}
import matchers/have_kind_and_sql_state.{have_kind_and_sql_state}
import matchers/have_reason.{have_reason}
import matchers/have_sql_state_message_position.{have_sql_state_message_position}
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
import matchers/run_on_configured_pool.{run_on_configured_pool}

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
              |> run_on_configured_pool(set_pool_size(_, 1), fn(connection) {
                all(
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
                  },
                  connection,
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
            |> run_on_configured_pool(set_pool_size(_, 1), fn(connection) {
              one(
                query("SELECT 41 + $1")
                  |> parameter(int, 1),
                single(int),
                connection,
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
            |> run_on_configured_pool(set_pool_size(_, 1), fn(connection) {
              load_optional_row(
                query("SELECT generate_series(1, $1)")
                  |> parameter(int, 0),
                single(int),
                connection,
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
            |> run_on_configured_pool(set_pool_size(_, 1), fn(connection) {
              load_optional_row(
                query("SELECT generate_series(1, $1)")
                  |> parameter(int, 1),
                single(int),
                connection,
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
            |> run_on_configured_pool(set_pool_size(_, 1), fn(connection) {
              load_optional_row(
                query("SELECT generate_series(1, $1)")
                  |> parameter(int, 2),
                single(int),
                connection,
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
            |> run_on_configured_pool(set_pool_size(_, 1), fn(connection) {
              use Nil <- try(run_sql(
                "CREATE TEMP TABLE executor_counts (id int4)",
                connection,
              ))

              use inserted <- try(affected(
                query(
                  "INSERT INTO executor_counts SELECT generate_series(1, 3)",
                ),
                connection,
              ))
              use updated <- try(affected(
                query("UPDATE executor_counts SET id = id + 10 WHERE id > $1")
                  |> parameter(int, 1),
                connection,
              ))
              Ok(#(inserted, updated))
            })
          // Assert
          actual_value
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
              |> run_on_configured_pool(set_pool_size(_, 1), fn(connection) {
                use Nil <- try(run_sql(
                  "CREATE TEMP TABLE executor_mismatch (id int4)",
                  connection,
                ))

                let inserted =
                  affected(
                    query("INSERT INTO executor_mismatch VALUES ($1)")
                      |> parameter(text, "1"),
                    connection,
                  )
                use count <- try(one(
                  query("SELECT count(*) FROM executor_mismatch"),
                  single(int),
                  connection,
                ))
                Ok(#(inserted, count))
              })
            // Assert
            actual_value
            |> be_ok()
            |> be_equal(#(
              Error(
                run_refused_query(PostgresError(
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
              |> run_on_configured_pool(set_pool_size(_, 1), fn(connection) {
                use Nil <- try(run_sql(
                  "CREATE TEMP TABLE executor_returning (id int4)",
                  connection,
                ))

                let inserted =
                  one(
                    query(
                      "INSERT INTO executor_returning VALUES (5) RETURNING id",
                    ),
                    single(text),
                    connection,
                  )
                use count <- try(one(
                  query("SELECT count(*) FROM executor_returning"),
                  single(int),
                  connection,
                ))
                Ok(#(inserted, count))
              })
            // Assert
            actual_value
            |> be_ok()
            |> be_equal(#(
              Error(
                run_refused_query(PostgresError(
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
              |> run_on_configured_pool(set_pool_size(_, 1), fn(connection) {
                one(
                  query("SELECT NULL::int4 AS total"),
                  single(int),
                  connection,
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
              |> run_on_configured_pool(set_pool_size(_, 1), fn(connection) {
                use Nil <- try(run_sql(
                  "CREATE TEMP TABLE executor_unique (id int4); "
                    <> "CREATE UNIQUE INDEX executor_unique_id ON executor_unique (id); "
                    <> "INSERT INTO executor_unique VALUES (1)",
                  connection,
                ))

                affected(
                  query("INSERT INTO executor_unique VALUES ($1)")
                    |> parameter(int, 1),
                  connection,
                )
              })
            // Assert
            actual_value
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
            |> run_on_configured_pool(set_pool_size(_, 1), fn(connection) {
              all(query("SELEC 1"), single(int), connection)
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
              |> run_on_configured_pool(
                set_query_timeout(_, TimeoutAfter(500)),
                fn(connection) {
                  affected(query("SELECT pg_sleep(5)"), connection)
                },
              )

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
              |> run_on_configured_pool(set_pool_size(_, 1), fn(connection) {
                use Nil <- try(run_sql(
                  "CREATE TEMP TABLE changing_table (id int4); INSERT INTO changing_table VALUES (1)",
                  connection,
                ))

                let select_all = query("SELECT * FROM changing_table")
                use _first <- try(all(select_all, single(int), connection))
                use _altered <- try(affected(
                  query("ALTER TABLE changing_table ADD COLUMN note text"),
                  connection,
                ))
                all(select_all, single(int), connection)
              })
            // Assert
            actual_value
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
            |> run_on_configured_pool(set_pool_size(_, 1), fn(connection) {
              affected(query("SELECT 1\u{0000}"), connection)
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
            |> run_on_configured_pool(set_pool_size(_, 1), fn(connection) {
              affected(query("COPY (SELECT 1) TO STDOUT"), connection)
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
        // Act
        let actual_value =
          execute_failure(<<"2", 4:32, { shutdown_reply() }:bits>>)
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(Server(shutdown_error()))
        |> or_fail_with("Expected the report as a Server reason")
      }),
      unit.it(
        "a failed later statement of a `run_sql` call is SqlStatementFailed",
        fn() {
          // Act
          let actual_value =
            sql_failure(<<{ insert_reply() }:bits, { duplicate_reply() }:bits>>)
            |> should
            |> be_ok()

          // Assert
          actual_value
          |> be_equal(SqlStatementFailed(
            statements_run: 1,
            server_error: duplicate_error(ErrorSeverity),
          ))
          |> or_fail_with(
            "Expected SqlStatementFailed after 1 statement with the report",
          )
        },
      ),
      unit.it("an ended connection is Server", fn() {
        // Act
        let actual_value =
          execute_failure(shutdown_reply()) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(Server(shutdown_error()))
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
            copy_failure(<<
              "1",
              4:32,
              "2",
              4:32,
              { insert_reply() }:bits,
              "Z",
              5:32,
              "I",
            >>)
            |> should
            |> be_ok()

          // Assert
          actual_value
          |> be_equal(CopyNotStarted(statement_ran: True))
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
          copy_failure(<<
            "1",
            4:32,
            "2",
            4:32,
            "H",
            9:32,
            1,
            1:16,
            1:16,
            { refusal() }:bits,
            "Z",
            5:32,
            "I",
          >>)
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(CopyNotStarted(statement_ran: False))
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
          describe_on_stopped_connection(first_driver_server.port)
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(error.ConnectionProcessDown)
        |> or_fail_with("Expected ConnectionProcessDown")
      }),
      unit.it("an undecodable message is UndecodableServerMessage", fn() {
        // Act
        let actual_value = prepare_failure(<<"!", 4:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UndecodableServerMessage(UnknownMessageType(33)))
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
          describe_on_stopped_connection(first_driver_server.port)
          |> should
          |> be_ok()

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
        let actual_value = invalid_query() |> should |> be_ok()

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
          prepare_failure(shutdown_reply()) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(Server(shutdown_error()))
        |> or_fail_with("Expected the report as a Server reason")
      }),
      unit.it("a refused statement keeps every field of its report", fn() {
        // Act
        let actual_value =
          prepare_failure(duplicate_reply()) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(Server(duplicate_error(ErrorSeverity)))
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
          execute_failure(<<"2", 4:32, { copy_reply() }:bits>>)
          |> should
          |> be_ok()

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
          execute_failure(<<"2", 4:32, { shutdown_reply() }:bits>>)
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(Server(shutdown_error()))
        |> or_fail_with("Expected RunFailed with the report as a Server reason")
      }),
      unit.it("a COPY statement is RunFailed", fn() {
        // Act
        let actual_value =
          execute_failure(<<"2", 4:32, { copy_reply() }:bits>>)
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(CopyStatementRefused(statements_run: 0))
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
        let actual_value = invalid_sql() |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(RequestNotWritable(error.ZeroByteInString("query")))
        |> or_fail_with(
          "Expected RequestNotWritable(ZeroByteInString(\"query\"))",
        )
      }),
      unit.it("a refused first statement is Server", fn() {
        // Act
        let actual_value = sql_failure(shutdown_reply()) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(Server(shutdown_error()))
        |> or_fail_with("Expected the report as a Server reason")
      }),
      unit.it(
        "a COPY statement after two statements is CopyStatementRefused",
        fn() {
          // Act
          let actual_value =
            sql_failure(<<
              { insert_reply() }:bits,
              { insert_reply() }:bits,
              { copy_reply() }:bits,
            >>)
            |> should
            |> be_ok()

          // Assert
          actual_value
          |> be_equal(CopyStatementRefused(statements_run: 2))
          |> or_fail_with("Expected CopyStatementRefused(statements_run: 2)")
        },
      ),
      unit.it("a COPY statement is CopyStatementRefused", fn() {
        // Act
        let actual_value = sql_failure(copy_reply()) |> should |> be_ok()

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
        let actual_value = copy_failure(shutdown_reply()) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(Server(shutdown_error()))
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
        let actual_value = write_failure(duplicate_reply()) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(Server(duplicate_error(ErrorSeverity)))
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
        let actual_value = prepare_failure(<<"!", 4:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UndecodableServerMessage(UnknownMessageType(33)))
        |> or_fail_with(
          "Expected UndecodableServerMessage(UnknownMessageType(33))",
        )
      }),
      unit.it("InvalidMessageLength(68, 2) is UndecodableServerMessage", fn() {
        // Act
        let actual_value = prepare_failure(<<"D", 2:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UndecodableServerMessage(InvalidMessageLength(68, 2)))
        |> or_fail_with(
          "Expected UndecodableServerMessage(InvalidMessageLength(68, 2))",
        )
      }),
      unit.it("InvalidMessageBody(68) is UndecodableServerMessage", fn() {
        // Act
        let actual_value =
          prepare_failure(<<"D", 5:32, 0>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UndecodableServerMessage(InvalidMessageBody(68)))
        |> or_fail_with(
          "Expected UndecodableServerMessage(InvalidMessageBody(68))",
        )
      }),
      unit.it("InvalidUtf8(84) is UndecodableServerMessage", fn() {
        // Act
        let actual_value =
          prepare_failure(
            frame(84, <<1:16, 255, 0, 0:32, 0:16, 23:32, 4:16, -1:32, 0:16>>),
          )
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(UndecodableServerMessage(InvalidUtf8(84)))
        |> or_fail_with("Expected UndecodableServerMessage(InvalidUtf8(84))")
      }),
      unit.it(
        "UnknownAuthenticationRequest(99) is UndecodableServerMessage",
        fn() {
          // Act
          let actual_value =
            prepare_failure(<<"R", 8:32, 99:32>>) |> should |> be_ok()

          // Assert
          actual_value
          |> be_equal(
            UndecodableServerMessage(UnknownAuthenticationRequest(99)),
          )
          |> or_fail_with(
            "Expected UndecodableServerMessage(UnknownAuthenticationRequest(99))",
          )
        },
      ),
      unit.it("UnknownTransactionStatus(88) is UndecodableServerMessage", fn() {
        // Act
        let actual_value =
          prepare_failure(<<"Z", 5:32, "X">>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UndecodableServerMessage(UnknownTransactionStatus(88)))
        |> or_fail_with(
          "Expected UndecodableServerMessage(UnknownTransactionStatus(88))",
        )
      }),
      unit.it("UnknownFormatCode(84, 2) is UndecodableServerMessage", fn() {
        // Act
        let actual_value =
          prepare_failure(<<
            "T",
            27:32,
            1:16,
            "id",
            0,
            0:32,
            0:16,
            23:32,
            4:16,
            -1:32,
            2:16,
          >>)
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(UndecodableServerMessage(UnknownFormatCode(84, 2)))
        |> or_fail_with(
          "Expected UndecodableServerMessage(UnknownFormatCode(84, 2))",
        )
      }),
      unit.it("InvalidSecretKeyLength(2) is UndecodableServerMessage", fn() {
        // Act
        let actual_value =
          prepare_failure(<<"K", 10:32, 1:32, 1, 2>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UndecodableServerMessage(InvalidSecretKeyLength(2)))
        |> or_fail_with(
          "Expected UndecodableServerMessage(InvalidSecretKeyLength(2))",
        )
      }),
      unit.it("MissingReportField(69, 67) is UndecodableServerMessage", fn() {
        // Act
        let actual_value =
          prepare_failure(frame(69, <<"SERROR", 0, "VERROR", 0, "Mm", 0, 0>>))
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(UndecodableServerMessage(MissingReportField(69, 67)))
        |> or_fail_with(
          "Expected UndecodableServerMessage(MissingReportField(69, 67))",
        )
      }),
      unit.it(
        "InvalidReportNumber(69, 80, \"x\") is UndecodableServerMessage",
        fn() {
          // Act
          let actual_value =
            prepare_failure(
              frame(69, <<
                "SERROR",
                0,
                "VERROR",
                0,
                "C42601",
                0,
                "Mm",
                0,
                "Px",
                0,
                0,
              >>),
            )
            |> should
            |> be_ok()

          // Assert
          actual_value
          |> be_equal(
            UndecodableServerMessage(InvalidReportNumber(69, 80, "x")),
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
          execute_failure(<<"2", 4:32, "R", 8:32, 0:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: AuthenticationOk,
          step: ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: AuthenticationOk, step: ReadingExecuteRows)",
        )
      }),
      unit.it("AuthenticationKerberosV5 is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          execute_failure(<<"2", 4:32, "R", 8:32, 2:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: AuthenticationKerberosV5,
          step: ReadingExecuteRows,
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
            execute_failure(<<"2", 4:32, "R", 8:32, 3:32>>) |> should |> be_ok()

          // Assert
          actual_value
          |> be_equal(UnexpectedServerMessage(
            message: AuthenticationCleartextPassword,
            step: ReadingExecuteRows,
          ))
          |> or_fail_with(
            "Expected UnexpectedServerMessage(message: AuthenticationCleartextPassword, step: ReadingExecuteRows)",
          )
        },
      ),
      unit.it("AuthenticationMd5Password is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          execute_failure(<<"2", 4:32, "R", 12:32, 5:32, 1, 2, 3, 4>>)
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: AuthenticationMd5Password,
          step: ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: AuthenticationMd5Password, step: ReadingExecuteRows)",
        )
      }),
      unit.it("AuthenticationGss is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          execute_failure(<<"2", 4:32, "R", 8:32, 7:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: AuthenticationGss,
          step: ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: AuthenticationGss, step: ReadingExecuteRows)",
        )
      }),
      unit.it("AuthenticationGssContinue is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          execute_failure(<<"2", 4:32, "R", 8:32, 8:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: AuthenticationGssContinue,
          step: ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: AuthenticationGssContinue, step: ReadingExecuteRows)",
        )
      }),
      unit.it("AuthenticationSspi is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          execute_failure(<<"2", 4:32, "R", 8:32, 9:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: AuthenticationSspi,
          step: ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: AuthenticationSspi, step: ReadingExecuteRows)",
        )
      }),
      unit.it("AuthenticationSasl is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          execute_failure(<<
            "2",
            4:32,
            "R",
            23:32,
            10:32,
            "SCRAM-SHA-256",
            0,
            0,
          >>)
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: AuthenticationSasl,
          step: ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: AuthenticationSasl, step: ReadingExecuteRows)",
        )
      }),
      unit.it("AuthenticationSaslContinue is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          execute_failure(<<"2", 4:32, "R", 8:32, 11:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: AuthenticationSaslContinue,
          step: ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: AuthenticationSaslContinue, step: ReadingExecuteRows)",
        )
      }),
      unit.it("AuthenticationSaslFinal is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          execute_failure(<<"2", 4:32, "R", 8:32, 12:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: AuthenticationSaslFinal,
          step: ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: AuthenticationSaslFinal, step: ReadingExecuteRows)",
        )
      }),
      unit.it("BackendKeyData is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          execute_failure(<<"2", 4:32, "K", 12:32, 1:32, 1, 2, 3, 4>>)
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: BackendKeyData,
          step: ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: BackendKeyData, step: ReadingExecuteRows)",
        )
      }),
      unit.it("BindComplete is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          execute_failure(<<"2", 4:32, "2", 4:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: error.BindComplete,
          step: ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: BindComplete, step: ReadingExecuteRows)",
        )
      }),
      unit.it("CloseComplete is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          execute_failure(<<"2", 4:32, "3", 4:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: CloseComplete,
          step: ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: CloseComplete, step: ReadingExecuteRows)",
        )
      }),
      unit.it("CommandComplete is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          prepare_failure(<<"C", 13:32, "SELECT 1", 0>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: CommandComplete,
          step: AwaitingParseComplete,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: CommandComplete, step: AwaitingParseComplete)",
        )
      }),
      unit.it("CopyData is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          execute_failure(<<"2", 4:32, "d", 4:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: CopyData,
          step: ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: CopyData, step: ReadingExecuteRows)",
        )
      }),
      unit.it("CopyDone is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          execute_failure(<<"2", 4:32, "c", 4:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: CopyDone,
          step: ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: CopyDone, step: ReadingExecuteRows)",
        )
      }),
      unit.it("CopyInResponse is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          prepare_failure(<<"G", 7:32, 1, 0:16>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: CopyInResponse,
          step: AwaitingParseComplete,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: CopyInResponse, step: AwaitingParseComplete)",
        )
      }),
      unit.it("CopyOutResponse is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          prepare_failure(<<"H", 7:32, 1, 0:16>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: CopyOutResponse,
          step: AwaitingParseComplete,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: CopyOutResponse, step: AwaitingParseComplete)",
        )
      }),
      unit.it("CopyBothResponse is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          prepare_failure(<<"W", 7:32, 1, 0:16>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: CopyBothResponse,
          step: AwaitingParseComplete,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: CopyBothResponse, step: AwaitingParseComplete)",
        )
      }),
      unit.it("DataRow is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          prepare_failure(<<"D", 6:32, 0:16>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: DataRow,
          step: AwaitingParseComplete,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: DataRow, step: AwaitingParseComplete)",
        )
      }),
      unit.it("EmptyQueryResponse is UnexpectedServerMessage", fn() {
        // Act
        let actual_value = prepare_failure(<<"I", 4:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: EmptyQueryResponse,
          step: AwaitingParseComplete,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: EmptyQueryResponse, step: AwaitingParseComplete)",
        )
      }),
      unit.it("ErrorResponse is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          prepare_failure(<<{ refusal() }:bits, { refusal() }:bits>>)
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: ErrorResponse,
          step: AwaitingReadyForQueryAfterError,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: ErrorResponse, step: AwaitingReadyForQueryAfterError)",
        )
      }),
      unit.it("FunctionCallResponse is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          execute_failure(<<"2", 4:32, "V", 8:32, -1:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: FunctionCallResponse,
          step: ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: FunctionCallResponse, step: ReadingExecuteRows)",
        )
      }),
      unit.it("NegotiateProtocolVersion is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          execute_failure(<<"2", 4:32, "v", 12:32, 3:16, 0:16, 0:32>>)
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: NegotiateProtocolVersion,
          step: ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NegotiateProtocolVersion, step: ReadingExecuteRows)",
        )
      }),
      unit.it("NoData is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          execute_failure(<<"2", 4:32, "n", 4:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: NoData,
          step: ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: ReadingExecuteRows)",
        )
      }),
      unit.it(
        "NoticeResponse during execution is delivered without failing the statement",
        fn() {
          // Act
          let actual_value = read_notice()

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> be_equal(#("progress", 0))
          |> or_fail_with("Expected the notice and the completed query")
        },
      ),
      unit.it(
        "NotificationResponse before authentication is UnexpectedLoginMessage",
        fn() {
          // Act
          let actual_value =
            login_failure(<<"A", 14:32, 1:32, "jobs", 0, 0>>)
            |> should
            |> be_ok()

          // Assert
          actual_value
          |> be_equal(
            error.ConnectFailed(error.UnexpectedLoginMessage(
              NotificationResponse,
            )),
          )
          |> or_fail_with(
            "Expected NotificationResponse to fail before authentication",
          )
        },
      ),
      unit.it("ParameterDescription is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          execute_failure(<<"2", 4:32, "t", 6:32, 0:16>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: ParameterDescription,
          step: ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: ParameterDescription, step: ReadingExecuteRows)",
        )
      }),
      unit.it(
        "ParameterStatus before authentication is UnexpectedLoginMessage",
        fn() {
          // Act
          let actual_value =
            login_failure(<<"S", 17:32, "TimeZone", 0, "UTC", 0>>)
            |> should
            |> be_ok()

          // Assert
          actual_value
          |> be_equal(
            error.ConnectFailed(error.UnexpectedLoginMessage(ParameterStatus)),
          )
          |> or_fail_with(
            "Expected ParameterStatus to fail before authentication",
          )
        },
      ),
      unit.it("ParseComplete is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          execute_failure(<<"2", 4:32, "1", 4:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: ParseComplete,
          step: ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: ParseComplete, step: ReadingExecuteRows)",
        )
      }),
      unit.it("PortalSuspended is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          execute_failure(<<"2", 4:32, "s", 4:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: PortalSuspended,
          step: ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: PortalSuspended, step: ReadingExecuteRows)",
        )
      }),
      unit.it("ReadyForQuery is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          execute_failure(<<"2", 4:32, "Z", 5:32, "I">>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: ReadyForQuery,
          step: ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: ReadyForQuery, step: ReadingExecuteRows)",
        )
      }),
      unit.it("RowDescription is UnexpectedServerMessage", fn() {
        // Act
        let actual_value =
          execute_failure(<<"2", 4:32, "T", 6:32, 0:16>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: RowDescription,
          step: ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: RowDescription, step: ReadingExecuteRows)",
        )
      }),
    ]),
    unit.group("protocol phases", [
      unit.it("AwaitingParseComplete is the step", fn() {
        // Act
        let actual_value = prepare_failure(<<"n", 4:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: NoData,
          step: AwaitingParseComplete,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: AwaitingParseComplete)",
        )
      }),
      unit.it("AwaitingParameterDescription is the step", fn() {
        // Act
        let actual_value =
          prepare_failure(<<"1", 4:32, "n", 4:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: NoData,
          step: AwaitingParameterDescription,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: AwaitingParameterDescription)",
        )
      }),
      unit.it("AwaitingStatementColumns is the step", fn() {
        // Act
        let actual_value =
          prepare_failure(<<"1", 4:32, "t", 6:32, 0:16, "1", 4:32>>)
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: ParseComplete,
          step: AwaitingStatementColumns,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: ParseComplete, step: AwaitingStatementColumns)",
        )
      }),
      unit.it("AwaitingBindComplete is the step", fn() {
        // Act
        let actual_value = execute_failure(<<"n", 4:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: NoData,
          step: AwaitingBindComplete,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: AwaitingBindComplete)",
        )
      }),
      unit.it("AwaitingPortalColumns is the step", fn() {
        // Act
        let actual_value =
          portal_failure(<<"1", 4:32, "2", 4:32, "1", 4:32>>)
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: ParseComplete,
          step: AwaitingPortalColumns,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: ParseComplete, step: AwaitingPortalColumns)",
        )
      }),
      unit.it("ReadingExecuteRows is the step", fn() {
        // Act
        let actual_value =
          execute_failure(<<"2", 4:32, "n", 4:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: NoData,
          step: ReadingExecuteRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: ReadingExecuteRows)",
        )
      }),
      unit.it("AwaitingStatementResult is the step", fn() {
        // Act
        let actual_value = sql_failure(<<"n", 4:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: NoData,
          step: AwaitingStatementResult,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: AwaitingStatementResult)",
        )
      }),
      unit.it("ReadingSqlRows is the step", fn() {
        // Act
        let actual_value =
          sql_failure(<<"T", 6:32, 0:16, "n", 4:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: NoData,
          step: ReadingSqlRows,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: ReadingSqlRows)",
        )
      }),
      unit.it("ReadingCopyOut is the step", fn() {
        // Act
        let actual_value =
          execute_failure(<<"2", 4:32, "H", 7:32, 1, 0:16, "n", 4:32>>)
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: NoData,
          step: ReadingCopyOut,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: ReadingCopyOut)",
        )
      }),
      unit.it("AwaitingCopyComplete is the step", fn() {
        // Act
        let actual_value =
          execute_failure(<<
            "2",
            4:32,
            "H",
            7:32,
            1,
            0:16,
            "c",
            4:32,
            "n",
            4:32,
          >>)
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: NoData,
          step: AwaitingCopyComplete,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: AwaitingCopyComplete)",
        )
      }),
      unit.it("AwaitingReadyForQuery is the step", fn() {
        // Act
        let actual_value =
          prepare_failure(<<"1", 4:32, "t", 6:32, 0:16, "n", 4:32, "n", 4:32>>)
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: NoData,
          step: AwaitingReadyForQuery,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: AwaitingReadyForQuery)",
        )
      }),
      unit.it("AwaitingReadyForQueryAfterError is the step", fn() {
        // Act
        let actual_value =
          prepare_failure(<<{ refusal() }:bits, "n", 4:32>>)
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: NoData,
          step: AwaitingReadyForQueryAfterError,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: AwaitingReadyForQueryAfterError)",
        )
      }),
      unit.it("AwaitingCloseComplete is the step", fn() {
        // Act
        let actual_value = close_failure(<<"n", 4:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(
          message: NoData,
          step: AwaitingCloseComplete,
        ))
        |> or_fail_with(
          "Expected UnexpectedServerMessage(message: NoData, step: AwaitingCloseComplete)",
        )
      }),
      unit.it("CopyingIn is the step", fn() {
        // Act
        let actual_value =
          write_failure(<<"n", 4:32>>)
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(UnexpectedServerMessage(message: NoData, step: CopyingIn))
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
      unit.it(
        "a nonfatal catalog refusal preserves the complete server report",
        fn() {
          // Act
          let result = rejected_lookup(90_000, Portal(duplicate_reply()))
          // Assert
          result
          |> should
          |> be_ok
          |> be_equal(Server(duplicate_error(ErrorSeverity)))
          |> or_fail_with("Expected every field of the catalog error")
        },
      ),
      unit.it("UnknownType(90000) maps", fn() {
        // Act
        let actual_value =
          rejected_lookup(90_000, catalog_rows([])) |> should |> be_ok()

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
          rejected_lookup(90_000, Portal(shutdown_reply())) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(Server(shutdown_error()))
        |> or_fail_with("Expected the report as a Server reason")
      }),
      unit.it("LoadFailed(FixedStatementAnswerUnexpected) maps", fn() {
        // Act
        let actual_value =
          rejected_lookup(
            90_000,
            Portal(<<"1", 4:32, "2", 4:32, "n", 4:32, { copy_reply() }:bits>>),
          )
          |> should
          |> be_ok()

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
          rejected_lookup(90_000, catalog_rows([[Text(<<"x">>)]]))
          |> should
          |> be_ok()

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
          rejected_lookup(90_000, invalid_kind()) |> should |> be_ok()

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
          rejected_lookup(90_000, missing_part()) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(error.UnreadableCatalog(error.MissingPart(90_000, 90_001)))
        |> or_fail_with("Expected UnreadableCatalog(MissingPart(90000, 90001))")
      }),
      unit.it("UnreadableCatalog(CircularDomain(90000)) maps", fn() {
        // Act
        let actual_value =
          rejected_lookup(90_000, circular_domain()) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(error.UnreadableCatalog(error.CircularDomain(90_000)))
        |> or_fail_with("Expected UnreadableCatalog(CircularDomain(90000))")
      }),
    ]),
    unit.group("checkout errors", [
      unit.it("a waiting checkout is refused when the pool stops", fn() {
        // Act
        let result = interrupted_checkout()
        // Assert
        result
        |> should
        |> be_ok
        |> be_equal(error.PoolStopped)
        |> or_fail_with(
          "Expected the waiting caller to hear that the pool stopped",
        )
      }),
      unit.it("a checkout timeout", fn() {
        // Act
        let actual_value = full_checkout() |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(NoConnection)
        |> or_fail_with("Expected NoConnection")
      }),
      unit.it("a failed connect", fn() {
        // Act
        let actual_value = failed_checkout() |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(error.ConnectFailed(error.SetupTimedOut))
        |> or_fail_with("Expected ConnectFailed(SetupTimedOut)")
      }),
      unit.it("a stopped pool", fn() {
        // Act
        let actual_value = stopped_checkout() |> should |> be_ok()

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
          config_failure(config(5436) |> set_pool_size(0)) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(InvalidConfig(InvalidPoolSize(0)))
        |> or_fail_with("Expected InvalidConfig(InvalidPoolSize(0))")
      }),
      unit.it("an invalid health check interval", fn() {
        // Act
        let actual_value =
          config_failure(config(5436) |> set_health_check_interval(0))
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(InvalidConfig(InvalidHealthCheckInterval(0)))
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
          config_failure(config(5436) |> host("a b"))
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(InvalidConfig(InvalidHost("a b")))
        |> or_fail_with("Expected InvalidHost(\"a b\")")
      }),
      unit.it("an invalid port", fn() {
        // Act
        let actual_value = config_failure(config(0)) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(InvalidConfig(InvalidPort(0)))
        |> or_fail_with("Expected InvalidPort(0)")
      }),
      unit.it("an empty user", fn() {
        // Act
        let actual_value =
          config_failure(config(5436) |> user("")) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(InvalidConfig(EmptyUser))
        |> or_fail_with("Expected EmptyUser")
      }),
      unit.it("a zero byte in the password", fn() {
        // Act
        let actual_value =
          config_failure(config(5436) |> password("a\u{0000}b"))
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(InvalidConfig(ZeroByteInPassword))
        |> or_fail_with("Expected ZeroByteInPassword")
      }),
      unit.it("a zero byte in a parameter", fn() {
        // Act
        let observed = observe_connection(config(5436), "a\u{0000}b")

        // Assert
        observed
        |> should
        |> be_ok()
        |> be_equal(InvalidConfig(ZeroByteInParameter("options")))
        |> or_fail_with("Expected a zero byte in a parameter")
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
        let observed = refused_connection()

        // Assert
        observed
        |> should
        |> be_ok()
        |> be_equal_parts
        |> or_fail_with("Expected a refused connect")
      }),
      unit.it("a connect timeout", fn() {
        // Act
        let observed =
          tls_refusal(start_fake_server(Answer(<<"S">>)), ConnectTimedOut(
            "localhost",
            _,
          ))

        // Assert
        observed
        |> should
        |> be_ok()
        |> be_equal_parts
        |> or_fail_with("Expected a connect timeout")
      }),
      unit.it("a failed DNS lookup", fn() {
        // Act
        let observed =
          observe_connection(config(5436) |> host("no-such-host.invalid"), "")

        // Assert
        observed
        |> should
        |> be_ok()
        |> be_equal(error.ConnectFailed(HostNotFound("no-such-host.invalid")))
        |> or_fail_with("Expected a failed DNS lookup")
      }),
      unit.it("a failed TLS handshake", fn() {
        // Act
        let observed = untrusted_connection()

        // Assert
        observed
        |> should
        |> be_ok()
        |> be_equal(error.ConnectFailed(error.TlsFailed(UnknownAuthority)))
        |> or_fail_with("Expected a failed TLS handshake")
      }),
      unit.it("a server with no TLS", fn() {
        // Act
        let observed = tls_failure(Answer(<<"N">>))

        // Assert
        observed
        |> should
        |> be_ok()
        |> be_equal(error.ConnectFailed(error.TlsFailed(ServerHasNoTls)))
        |> or_fail_with("Expected a server with no TLS")
      }),
      unit.it("a TLS request answered with an error", fn() {
        // Act
        let observed = tls_failure(Answer(<<"E", 5:32, 0>>))

        // Assert
        observed
        |> should
        |> be_ok()
        |> be_equal(
          error.ConnectFailed(error.TlsFailed(TlsRequestAnsweredWithError)),
        )
        |> or_fail_with("Expected a TLS request answered with an error")
      }),
      unit.it("an unexpected TLS answer", fn() {
        // Act
        let observed = tls_failure(Answer(<<"X">>))

        // Assert
        observed
        |> should
        |> be_ok()
        |> be_equal(
          error.ConnectFailed(error.TlsFailed(UnexpectedTlsAnswer(88))),
        )
        |> or_fail_with("Expected an unexpected TLS answer")
      }),
      unit.it("bytes before TLS", fn() {
        // Act
        let observed = tls_failure(Answer(<<"S", "R">>))

        // Assert
        observed
        |> should
        |> be_ok()
        |> be_equal(
          error.ConnectFailed(error.TlsFailed(BytesBeforeTlsHandshake)),
        )
        |> or_fail_with("Expected bytes before TLS")
      }),
      unit.it("a server that closed the connect", fn() {
        // Act
        let observed =
          tls_refusal(start_closing_server(), ConnectClosed("localhost", _))

        // Assert
        observed
        |> should
        |> be_ok()
        |> be_equal_parts
        |> or_fail_with("Expected a server that closed the connect")
      }),
      unit.it("a reset of the connect", fn() {
        // Act
        let observed =
          tls_refusal(start_fake_server(ResetPeer), ConnectReset("localhost", _))

        // Assert
        observed
        |> should
        |> be_ok()
        |> be_equal_parts
        |> or_fail_with("Expected a reset of the connect")
      }),
      unit.it("a socket that failed during the login", fn() {
        // Act
        let observed = closed_login()

        // Assert
        observed
        |> should
        |> be_ok()
        |> be_equal(error.ConnectFailed(ConnectionBroke(ClosedByServer)))
        |> or_fail_with("Expected a socket that failed during the login")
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
        let observed = mismatched_host()

        // Assert
        observed
        |> should
        |> be_ok()
        |> be_equal(
          error.ConnectFailed(error.TlsFailed(CertificateHostMismatch)),
        )
        |> or_fail_with("Expected a host name mismatch")
      }),
      unit.it("an expired certificate", fn() {
        // Act
        let observed =
          tls_failure(Tls(
            "test/fixtures/ssl/expired.crt",
            "test/fixtures/ssl/expired.key",
          ))

        // Assert
        observed
        |> should
        |> be_ok()
        |> be_equal(error.ConnectFailed(error.TlsFailed(CertificateExpired)))
        |> or_fail_with("Expected an expired certificate")
      }),
      unit.it("an unreadable authority file", fn() {
        // Act
        let observed = authority_failure("test/fixtures/ssl/missing.crt")

        // Assert
        observed
        |> should
        |> be_ok()
        |> be_equal(
          error.ConnectFailed(
            error.TlsFailed(AuthorityFileUnreadable(
              "test/fixtures/ssl/missing.crt",
              "enoent",
            )),
          ),
        )
        |> or_fail_with("Expected an unreadable authority file")
      }),
      unit.it("an empty authority file", fn() {
        // Act
        let observed = authority_failure("test/fixtures/ssl/no_certificate.pem")

        // Assert
        observed
        |> should
        |> be_ok()
        |> be_equal(
          error.ConnectFailed(
            error.TlsFailed(AuthorityFileEmpty(
              "test/fixtures/ssl/no_certificate.pem",
            )),
          ),
        )
        |> or_fail_with("Expected an empty authority file")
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
        let actual_value = login_failure(<<1, 4:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(
          error.ConnectFailed(UndecodableLoginMessage(UnknownMessageType(1))),
        )
        |> or_fail_with(
          "Expected UndecodableLoginMessage(UnknownMessageType(1))",
        )
      }),
      unit.it("a setup timeout", fn() {
        // Act
        let observed = stalled_login()

        // Assert
        observed
        |> should
        |> be_ok()
        |> be_equal(error.ConnectFailed(error.SetupTimedOut))
        |> or_fail_with("Expected a setup timeout")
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
          login_failure(
            frame(69, <<
              "SFATAL",
              0,
              "VFATAL",
              0,
              "C57P01",
              0,
              "Mterminating connection due to administrator command",
              0,
              0,
            >>),
          )
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(error.ConnectFailed(error.LoginRefused(shutdown_error())))
        |> or_fail_with(
          "Expected LoginRefused(server_error_from_report(report()))",
        )
      }),
      unit.it("an unexpected login message", fn() {
        // Act
        let actual_value = login_failure(<<"n", 4:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(error.ConnectFailed(UnexpectedLoginMessage(NoData)))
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
          login_failure(frame(82, <<10:32, "A", 0, "B", 0, 0>>))
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(
          error.ConnectFailed(error.UnsupportedLoginMethod("SASL (A, B)")),
        )
        |> or_fail_with("Expected UnsupportedLoginMethod(\"SASL (A, B)\")")
      }),
      unit.it("an unsupported Kerberos login", fn() {
        // Act
        let actual_value =
          login_failure(<<"R", 8:32, 2:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(
          error.ConnectFailed(error.UnsupportedLoginMethod("Kerberos V5")),
        )
        |> or_fail_with("Expected UnsupportedLoginMethod(\"Kerberos V5\")")
      }),
      unit.it("an unsupported GSSAPI login", fn() {
        // Act
        let actual_value =
          login_failure(<<"R", 8:32, 7:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(error.ConnectFailed(error.UnsupportedLoginMethod("GSSAPI")))
        |> or_fail_with("Expected UnsupportedLoginMethod(\"GSSAPI\")")
      }),
      unit.it("an unsupported SSPI login", fn() {
        // Act
        let actual_value =
          login_failure(<<"R", 8:32, 9:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(error.ConnectFailed(error.UnsupportedLoginMethod("SSPI")))
        |> or_fail_with("Expected UnsupportedLoginMethod(\"SSPI\")")
      }),
      unit.it("a missing password", fn() {
        // Act
        let actual_value = missing_password() |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(error.ConnectFailed(PasswordRequired("MD5")))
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
          login_failure(frame(82, <<10:32, "SCRAM-SHA-256-PLUS", 0, 0>>))
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(error.ConnectFailed(ChannelBindingOfferedWithoutTls))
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
          login_failure(<<"v", 12:32, 3:16, 9:16, 0:32>>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(error.ConnectFailed(UnsupportedProtocolVersion(3, 9)))
        |> or_fail_with("Expected UnsupportedProtocolVersion(3, 9)")
      }),
      unit.it("an invalid server-first-message", fn() {
        // Act
        let actual_value = challenge_failure("x") |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(
          error.ConnectFailed(ScramFailed(InvalidServerFirstMessage(<<"x">>))),
        )
        |> or_fail_with(
          "Expected ScramFailed(InvalidServerFirstMessage(<<\"x\">>))",
        )
      }),
      unit.it("a mandatory extension", fn() {
        // Act
        let actual_value = challenge_failure("m=mandatory") |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(
          error.ConnectFailed(ScramFailed(MandatoryExtension("m=mandatory"))),
        )
        |> or_fail_with(
          "Expected ScramFailed(MandatoryExtension(\"m=mandatory\"))",
        )
      }),
      unit.it("a server nonce that is too long", fn() {
        // Act
        let actual_value =
          challenge_failure("r=" <> repeat("n", 5000) <> ",s=YWJjZA==,i=4096")
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(error.ConnectFailed(ScramFailed(ServerNonceTooLong(5000))))
        |> or_fail_with("Expected ScramFailed(ServerNonceTooLong(5000))")
      }),
      unit.it("a password that is too long", fn() {
        // Act
        let actual_value = long_password() |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(error.ConnectFailed(PasswordTooLong(65_531)))
        |> or_fail_with("Expected PasswordTooLong(65531)")
      }),
      unit.it("a nonce mismatch", fn() {
        // Act
        let actual_value =
          challenge_failure("r=abc,s=YWJjZA==,i=4096") |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(
          error.ConnectFailed(ScramFailed(ServerNonceMismatch("abc"))),
        )
        |> or_fail_with("Expected ScramFailed(ServerNonceMismatch(\"abc\"))")
      }),
      unit.it("an invalid salt", fn() {
        // Act
        let actual_value =
          challenge_failure("r=abc,s=!,i=4096") |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(error.ConnectFailed(ScramFailed(InvalidSalt("!"))))
        |> or_fail_with("Expected ScramFailed(InvalidSalt(\"!\"))")
      }),
      unit.it("an invalid iteration count", fn() {
        // Act
        let actual_value =
          challenge_failure("r=abc,s=YWJjZA==,i=0") |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(
          error.ConnectFailed(ScramFailed(InvalidIterationCount("0"))),
        )
        |> or_fail_with("Expected ScramFailed(InvalidIterationCount(\"0\"))")
      }),
      unit.it("an invalid server-final-message", fn() {
        // Act
        let actual_value = final_failure(<<"x">>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(
          error.ConnectFailed(ScramFailed(InvalidServerFinalMessage(<<"x">>))),
        )
        |> or_fail_with(
          "Expected ScramFailed(InvalidServerFinalMessage(<<\"x\">>))",
        )
      }),
      unit.it("an error of the server", fn() {
        // Act
        let actual_value =
          final_failure(<<"e=invalid-proof">>) |> should |> be_ok()

        // Assert
        actual_value
        |> be_equal(
          error.ConnectFailed(ScramFailed(ServerReportedError("invalid-proof"))),
        )
        |> or_fail_with(
          "Expected ScramFailed(ServerReportedError(\"invalid-proof\"))",
        )
      }),
      unit.it("a signature mismatch", fn() {
        // Act
        let actual_value =
          final_failure(<<"v=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=">>)
          |> should
          |> be_ok()

        // Assert
        actual_value
        |> be_equal(error.ConnectFailed(ScramFailed(ServerSignatureMismatch)))
        |> or_fail_with("Expected ScramFailed(ServerSignatureMismatch)")
      }),
    ]),
  ])
}
