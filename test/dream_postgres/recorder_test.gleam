//// The recorder: each scenario is recorded against PostgreSQL 16 once in
//// the setup, and each test plays one back on a connection whose port has
//// no server, so playback cannot reach a database.

import dream_postgres/codec
import dream_postgres/config.{add_secret_column, intercept, record}
import dream_postgres/copy.{run_copy_from, run_copy_to}
import dream_postgres/error.{
  RecordingInUse, RecordingNotFound, RecordingNotRead, RecordingNotWritten,
  SecretColumnNotReplaced,
}
import dream_postgres/interceptor.{SqlAnswer, command}
import dream_postgres/normalize.{apply_normalizer, create_timestamp_normalizer}
import dream_postgres/pool.{
  add_connection_interceptor, create_named_connection, create_pool_child,
  create_pool_name, pool_name_to_hidden, start_pool, stop_pool,
}
import dream_postgres/posix.{Eacces, Eisdir, Enotdir}
import dream_postgres/query.{affected, query}
import dream_postgres/recorder.{
  Passthrough, Record, RecordMissing, mode, start_recorder,
}
import dream_postgres/row.{single}
import dream_postgres/table.{table}
import dream_test/context.{setup}
import dream_test/matchers.{
  be_equal, be_error, be_ok, contain_string, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit_context.{describe, it}
import fixtures/copy_users.{user_fields, users}
import fixtures/interceptors.{answer_with}
import fixtures/recorded_scenarios.{
  type RecordedRuns, api_key, check_other_password,
  check_password_against_other_hash, check_password_in_plain, closed_port,
  commit_after_conflict, copy_of, count_array, count_in_transaction,
  count_with_text, first_path, insert_twice, new_path, normalized, password,
  read_missing_column, read_null, read_series, read_series_divided_by_zero,
  read_token, record_all, remove, run_failing_sql, run_two_statements,
  select_four, select_missing_column, select_nothing, select_series,
  select_series_twice, select_three_then_two, select_two_series, server_port,
  start_in_ended_process, start_supervised_playback, start_when_free,
  store_into_missing_table, store_users, update_rows,
}
import fixtures/server_pools
import fixtures/supervisors.{restart_named_pool}
import gleam/bit_array.{base16_encode}
import gleam/int.{to_string}
import gleam/list.{prepend}
import gleam/otp/static_supervisor.{OneForOne, add, new, start}
import gleam/result.{map, map_error, replace_error, try}
import gleam/string.{inspect, lowercase}
import matchers/be_equal_parts.{be_equal_parts}
import matchers/have_cause.{have_cause}
import matchers/have_reason.{have_reason}
import matchers/not_contain_text.{not_contain_text}
import matchers/play_back.{play_back}
import matchers/read_recording_file.{read_recording_file}
import matchers/read_recording_pair.{read_recording_pair}
import matchers/run_and_stop_supervisor.{run_and_stop_supervisor}
import matchers/run_with_recorder.{run_with_recorder}
import matchers/summarise_error.{summarise_error}
import simplifile.{
  create_directory, create_directory_all, delete, is_file, read,
  set_permissions_octal, write,
}

/// The recorder tests, with the recordings made once for all of them.
pub fn tests() -> TestSuite {
  describe("recorder", setup(record_all, teardown: remove), [
    it("all replays its rows", fn(runs: RecordedRuns) {
      // Act
      let actual_value =
        runs
        |> should
        |> play_back("all", select_series)

      // Assert
      actual_value
      |> be_ok()
      |> be_equal("[1, 2, 3]")
      |> or_fail_with("Expected the three recorded rows")
    }),
    it(
      "the same SQL with other parameters replays its own answer",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("two_parameters", select_two_series)

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("#([1, 2], [1, 2, 3])")
        |> or_fail_with("Expected two rows, then three rows")
      },
    ),
    it(
      "one replays its row, read from an array parameter",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("one", count_array)

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("3")
        |> or_fail_with("Expected the length 3")
      },
    ),
    it("maybe_one replays no row", fn(runs: RecordedRuns) {
      // Act
      let actual_value =
        runs
        |> should
        |> play_back("maybe_one", select_nothing)

      // Assert
      actual_value
      |> be_ok()
      |> be_equal("None")
      |> or_fail_with("Expected no row")
    }),
    it("affected replays its row count", fn(runs: RecordedRuns) {
      // Act
      let actual_value =
        runs
        |> should
        |> play_back("affected", update_rows)

      // Assert
      actual_value
      |> be_ok()
      |> be_equal("3")
      |> or_fail_with("Expected 3 rows updated")
    }),
    it("a `run_sql` call replays", fn(runs: RecordedRuns) {
      // Act
      let actual_value =
        runs
        |> should
        |> play_back("run_sql", run_two_statements)

      // Assert
      actual_value
      |> be_ok()
      |> be_equal("Nil")
      |> or_fail_with("Expected the `run_sql` call to succeed")
    }),
    it(
      "a failed statement of a `run_sql` call replays its server error",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("run_sql_failure", run_failing_sql)

        // Assert
        actual_value
        |> be_error()
        |> summarise_error()
        |> be_equal("invalid SqlStatementFailed 1 22012")
        |> or_fail_with("Expected the division by zero of the second statement")
      },
    ),
    it("a transaction replays its steps and its commit", fn(runs: RecordedRuns) {
      // Act
      let actual_value =
        runs
        |> should
        |> play_back("transaction", count_in_transaction)

      // Assert
      actual_value
      |> be_ok()
      |> be_equal("1")
      |> or_fail_with("Expected one row in the transaction")
    }),
    it(
      "a commit after a failed statement replays its rollback",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("rolled_back", commit_after_conflict)

        // Assert
        actual_value
        |> be_error()
        |> summarise_error()
        |> be_equal("failed CommitRolledBack 23505")
        |> or_fail_with("Expected the rollback with the unique violation")
      },
    ),
    it(
      "copy_from replays the count of the rows it sent",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("copy_from", store_users)

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("#(3, 3)")
        |> or_fail_with("Expected three rows stored and counted")
      },
    ),
    it(
      "copy_from into a missing table replays its server error",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("copy_from_refused", store_into_missing_table)

        // Assert
        actual_value
        |> be_error()
        |> summarise_error()
        |> be_equal("failed 42P01")
        |> or_fail_with("Expected an undefined table")
      },
    ),
    it("copy_to replays its rows through the reader", fn(runs: RecordedRuns) {
      // Act
      let actual_value =
        runs
        |> should
        |> play_back("copy_to", read_series)

      // Assert
      actual_value
      |> be_ok()
      |> be_equal("[3, 2, 1]")
      |> or_fail_with("Expected the three rows folded")
    }),
    it(
      "copy_to replays the server error that ended its stream",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("copy_to_failure", read_series_divided_by_zero)

        // Assert
        actual_value
        |> be_error()
        |> summarise_error()
        |> be_equal("invalid 22012")
        |> or_fail_with("Expected the division by zero")
      },
    ),
    it(
      "copy_to of a missing column replays its server error",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("copy_to_refused", read_missing_column)

        // Assert
        actual_value
        |> be_error()
        |> summarise_error()
        |> be_equal("failed 42703")
        |> or_fail_with("Expected an undefined column")
      },
    ),
    it(
      "a copy_to that the reader failed is not recorded",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("copy_to_unexpected_null", read_null)

        // Assert
        actual_value
        |> be_error()
        |> summarise_error()
        |> be_equal("failed RequestNotRecorded(\"SELECT NULL::int4\")")
        |> or_fail_with("Expected the COPY not recorded")
      },
    ),
    it("a unique violation replays as Conflict", fn(runs: RecordedRuns) {
      // Act
      let actual_value =
        runs
        |> should
        |> play_back("conflict", insert_twice)

      // Assert
      actual_value
      |> be_error()
      |> summarise_error()
      |> be_equal("conflict 23505")
      |> or_fail_with("Expected the second insert to be a conflict")
    }),
    it(
      "a statement refused before its parameters replays",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("statement_refused", select_missing_column)

        // Assert
        actual_value
        |> be_error()
        |> summarise_error()
        |> be_equal("failed 42703")
        |> or_fail_with("Expected an undefined column")
      },
    ),
    it(
      "a statement that failed in the client is not recorded",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("parameter_mismatch", count_with_text)

        // Assert
        actual_value
        |> be_error()
        |> summarise_error()
        |> be_equal(
          "failed RequestNotRecorded(\"SELECT cardinality($1::int4[])\")",
        )
        |> or_fail_with("Expected the statement not recorded")
      },
    ),
    it(
      "a request with other parameters than the next recorded one is not matched",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("all", select_four)

        // Assert
        actual_value
        |> be_error()
        |> summarise_error()
        |> be_equal(
          "failed RequestNotMatched(\"SELECT x FROM generate_series(1, $1) AS x\", \"SELECT x FROM generate_series(1, $1) AS x\")",
        )
        |> or_fail_with("Expected the request not matched, with both SQL texts")
      },
    ),
    it(
      "a request of another kind than the next recorded one is not matched",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("run_sql", select_series)

        // Assert
        actual_value
        |> be_error()
        |> summarise_error()
        |> be_equal(
          "failed RequestNotMatched(\"SELECT 1; SELECT 2\", \"SELECT x FROM generate_series(1, $1) AS x\")",
        )
        |> or_fail_with(
          "Expected the statement not matched to the `run_sql` call",
        )
      },
    ),
    it(
      "values of other SQL that the recorded types cannot write are not matched",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("one", select_series)

        // Assert
        actual_value
        |> be_error()
        |> summarise_error()
        |> be_equal(
          "failed RequestNotMatched(\"SELECT cardinality($1::int4[])\", \"SELECT x FROM generate_series(1, $1) AS x\")",
        )
        |> or_fail_with("Expected the other SQL not matched")
      },
    ),
    it(
      "a codec that does not take the recorded type is refused",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("one", count_with_text)

        // Assert
        actual_value
        |> be_error()
        |> summarise_error()
        |> be_equal("failed ParameterTypeMismatch(1, \"_int4\", \"text\")")
        |> or_fail_with("Expected the text codec refused for int4[]")
      },
    ),
    it("playback follows the recorded order", fn(runs: RecordedRuns) {
      // Act
      let actual_value =
        runs
        |> should
        |> play_back("two_parameters", select_three_then_two)

      // Assert
      actual_value
      |> be_error()
      |> summarise_error()
      |> be_equal(
        "failed RequestNotMatched(\"SELECT x FROM generate_series(1, $1) AS x\", \"SELECT x FROM generate_series(1, $1) AS x\")",
      )
      |> or_fail_with("Expected the second recorded request out of order")
    }),
    it(
      "a request after the last recorded one is not recorded",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("all", select_series_twice)

        // Assert
        actual_value
        |> be_error()
        |> summarise_error()
        |> be_equal(
          "failed RequestNotRecorded(\"SELECT x FROM generate_series(1, $1) AS x\")",
        )
        |> or_fail_with("Expected no request after the last one")
      },
    ),
    it(
      "match.sql_only plays back the recorded answer for other parameters",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("series_sql_only", select_four)

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("[1, 2, 3]")
        |> or_fail_with("Expected the rows recorded for 3")
      },
    ),
    it(
      "a key of the app plays back the recorded answer of the same name",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("named_key", check_password_in_plain)

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("True")
        |> or_fail_with("Expected the answer recorded for the name")
      },
    ),
    it(
      "a secret parameter plays back with another value",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("secret", check_other_password)

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("True")
        |> or_fail_with("Expected the recorded answer for another password")
      },
    ),
    it(
      "a parameter next to a secret one still matches exactly",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("secret", check_password_against_other_hash)

        // Assert
        actual_value
        |> be_error()
        |> summarise_error()
        |> be_equal(
          "failed RequestNotMatched(\"SELECT encode(sha256(convert_to($1, 'UTF8')), 'hex') = $2\", \"SELECT encode(sha256(convert_to($1, 'UTF8')), 'hex') = $2\")",
        )
        |> or_fail_with("Expected another hash not matched")
      },
    ),
    it(
      "a parameter that is not secret does not match a recorded secret",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("secret", check_password_in_plain)

        // Assert
        actual_value
        |> be_error()
        |> summarise_error()
        |> be_equal(
          "failed RequestNotMatched(\"SELECT encode(sha256(convert_to($1, 'UTF8')), 'hex') = $2\", \"SELECT encode(sha256(convert_to($1, 'UTF8')), 'hex') = $2\")",
        )
        |> or_fail_with("Expected the plain password not matched")
      },
    ),
    it(
      "the recording file holds no bytes of a secret parameter",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> read_recording_file("secret")

        // Assert
        actual_value
        |> not_contain_text(
          base16_encode(<<password:utf8>>)
          |> lowercase,
        )
        |> or_fail_with("Expected no hex of the password in the file")
      },
    ),
    it(
      "the recording file holds no text of a secret parameter",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> read_recording_file("secret")

        // Assert
        actual_value
        |> not_contain_text(password)
        |> or_fail_with("Expected no text of the password in the file")
      },
    ),
    it(
      "the recording file keeps the codec of a secret parameter",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> read_recording_file("secret")

        // Assert
        actual_value
        |> contain_string("{\"secret\":{\"codec\":\"text\"}}")
        |> or_fail_with("Expected the secret mark with its codec")
      },
    ),
    it("two record runs write the same bytes", fn(runs: RecordedRuns) {
      // Act
      let actual_value =
        runs
        |> should
        |> read_recording_pair("identical")

      // Assert
      actual_value
      |> be_equal_parts
      |> or_fail_with("Expected the same file from both runs")
    }),
    it(
      "two record runs with a generated UUID and now() write the same bytes",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> read_recording_pair("api_key")

        // Assert
        actual_value
        |> be_equal_parts
        |> or_fail_with("Expected the same file from both runs")
      },
    ),
    it(
      "the UUID of an answer plays back as its placeholder in the next parameter",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("api_key", api_key().run)

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(
          "deadbeef-dead-4eef-8ead-beef00000001 token-redacted 2024-01-01T00:00:00Z",
        )
        |> or_fail_with(
          "Expected the placeholder, the secret column and the fixed time",
        )
      },
    ),
    it(
      "the recording file holds the bytes of the UUID placeholder",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> read_recording_file("api_key")

        // Assert
        actual_value
        |> contain_string("deadbeefdead4eef8eadbeef00000001")
        |> or_fail_with("Expected the placeholder in the uuid cells")
      },
    ),
    it(
      "the recording file holds the replaced text of the SQL",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> read_recording_file("api_key")

        // Assert
        actual_value
        |> contain_string("'sk_test_' || md5(random()::text)")
        |> or_fail_with("Expected sk_test_ in the SQL")
      },
    ),
    it(
      "the recording file holds no text of a secret in the SQL",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> read_recording_file("api_key")

        // Assert
        actual_value
        |> not_contain_text("sk_live_")
        |> or_fail_with("Expected no sk_live_ in the file")
      },
    ),
    it(
      "the recording file holds no bytes of a secret column",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> read_recording_file("api_key")

        // Assert
        actual_value
        |> not_contain_text(base16_encode(<<"sk_live_":utf8>>) |> lowercase)
        |> or_fail_with("Expected no hex of the live token in the file")
      },
    ),
    it(
      "an answer of another kind from a recorder interceptor is not saved",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> read_recording_file("other_kind")

        // Assert
        actual_value
        |> contain_string("\"entries\": []")
        |> or_fail_with("Expected no entry")
      },
    ),
    it(
      "an interceptor added to a playback connection runs first",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("all", fn(connection) {
            query("UPDATE nothing")
            |> affected(add_connection_interceptor(
              connection,
              using: answer_with(command("UPDATE 7")),
            ))
            |> map(to_string)
          })

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("7")
        |> or_fail_with("Expected the answer of the interceptor")
      },
    ),
    it(
      "stop of a playback connection stops its recorder",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("all", fn(connection) {
            stop_pool(connection)
            select_series(connection)
          })

        // Assert
        actual_value
        |> be_error()
        |> summarise_error()
        |> be_equal("unavailable RecorderStopped")
        |> or_fail_with("Expected the recorder stopped")
      },
    ),
    it(
      "copy_from answered with a `run_sql` call answer fails",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("all", fn(connection) {
            run_copy_from(
              add_connection_interceptor(
                connection,
                using: answer_with(Ok(SqlAnswer(results: []))),
              ),
              into: table("users"),
              columns: ["id", "email"],
              rows: users(),
              write: user_fields,
            )
            |> map(to_string)
          })

        // Assert
        actual_value
        |> be_error()
        |> summarise_error()
        |> be_equal(
          "failed InterceptorFailed(\"an interceptor answered a COPY FROM with the answer of another kind of request\")",
        )
        |> or_fail_with("Expected the answer refused")
      },
    ),
    it(
      "copy_to answered with a `run_sql` call answer fails",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          runs
          |> should
          |> play_back("all", fn(connection) {
            run_copy_to(
              query("SELECT 1"),
              add_connection_interceptor(
                connection,
                using: answer_with(Ok(SqlAnswer(results: []))),
              ),
              read: single(codec.int),
              from: [],
              with: prepend,
            )
            |> map(inspect)
          })

        // Assert
        actual_value
        |> be_error()
        |> summarise_error()
        |> be_equal(
          "failed InterceptorFailed(\"an interceptor answered a COPY TO with the answer of another kind of request\")",
        )
        |> or_fail_with("Expected the answer refused")
      },
    ),
    it(
      "RecordMissing plays back a recording that exists",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          copy_of(runs, "all")
          |> map(fn(path) {
            recorder.recorder(file: path)
            |> mode(RecordMissing)
            |> normalized
          })

        // Assert
        actual_value
        |> should
        |> be_ok()
        |> run_with_recorder(server_pools.config(closed_port), select_series)
        |> be_ok()
        |> be_equal("[1, 2, 3]")
        |> or_fail_with("Expected the recorded rows with no database")
      },
    ),
    it(
      "RecordMissing records a recording that is missing",
      fn(runs: RecordedRuns) {
        // Arrange
        let path = new_path(runs, "record_missing")

        // Act
        let actual_value =
          recorder.recorder(file: path)
          |> mode(RecordMissing)
          |> should
          |> run_with_recorder(server_pools.config(server_port), fn(connection) {
            let _rows = select_series(connection)
            read(path)
          })

        // Assert
        actual_value
        |> be_ok()
        |> contain_string("generate_series")
        |> or_fail_with("Expected the request saved")
      },
    ),
    it("Passthrough runs each request on the database", fn(runs: RecordedRuns) {
      // Act
      let actual_value =
        recorder.recorder(file: new_path(runs, "passthrough"))
        |> mode(Passthrough)
        |> should
        |> run_with_recorder(server_pools.config(server_port), select_four)

      // Assert
      actual_value
      |> be_ok()
      |> be_equal("[1, 2, 3, 4]")
      |> or_fail_with("Expected the rows of the database")
    }),
    it("Passthrough writes no file", fn(runs: RecordedRuns) {
      // Arrange
      let path = new_path(runs, "passthrough")

      // Act
      let actual_value =
        recorder.recorder(file: path)
        |> mode(Passthrough)
        |> should
        |> run_with_recorder(server_pools.config(server_port), fn(connection) {
          let _rows = select_series(connection)
          is_file(path)
        })

      // Assert
      actual_value
      |> be_equal(Ok(False))
      |> or_fail_with("Expected no file")
    }),
    it("a path that another recorder holds is refused", fn(runs: RecordedRuns) {
      // Arrange
      let path = new_path(runs, "held")

      // Act
      let actual_value =
        recorder.recorder(file: path)
        |> mode(Passthrough)
        |> should
        |> run_with_recorder(server_pools.config(server_port), fn(_connection) {
          recorder.recorder(file: path)
          |> mode(Passthrough)
          |> start_recorder
        })

      // Assert
      actual_value
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(RecordingInUse(path:))
      |> or_fail_with("Expected the path refused")
    }),
    it(
      "a path is free again after its connection stops",
      fn(runs: RecordedRuns) {
        // Arrange
        let path = new_path(runs, "freed")
        let _first_run =
          recorder.recorder(file: path)
          |> mode(Passthrough)
          |> start_recorder
          |> try(fn(test_recorder) {
            server_pools.config(server_port)
            |> record(test_recorder)
            |> start_pool
          })
          |> map(stop_pool)

        // Act
        let actual_value =
          recorder.recorder(file: path)
          |> mode(Passthrough)
          |> start_recorder

        // Assert
        actual_value
        |> should
        |> be_ok()
        |> or_fail_with("Expected the path free after the first stop")
      },
    ),
    it(
      "a recorder stops when the process that started it ends",
      fn(runs: RecordedRuns) {
        // Arrange
        let path = new_path(runs, "owner_ended")
        start_in_ended_process(path)

        // Act
        let actual_value = start_when_free(path)

        // Assert
        actual_value
        |> should
        |> be_ok()
        |> or_fail_with("Expected the path free after its owner ended")
      },
    ),
    it("playback of a missing file fails to start", fn(runs: RecordedRuns) {
      // Arrange
      let path = new_path(runs, "missing")

      // Act
      let actual_value =
        recorder.recorder(file: path)
        |> start_recorder

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(RecordingNotFound(path:))
      |> or_fail_with("Expected the missing file named")
    }),
    it("a file that is not a recording fails to start", fn(runs: RecordedRuns) {
      // Arrange
      let path = new_path(runs, "not_a_recording")
      let _written =
        create_directory_all(runs.directory <> "/new")
        |> try(fn(_made) { write(path, "{}") })

      // Act
      let actual_value =
        recorder.recorder(file: path)
        |> start_recorder

      // Assert
      actual_value
      |> should
      |> be_error()
      |> summarise_error()
      |> contain_string("failed RecordingNotDecoded(")
      |> or_fail_with("Expected the file not decoded")
    }),
    it("a file that cannot be read fails to start", fn(runs: RecordedRuns) {
      // Arrange
      let path = new_path(runs, "unreadable")
      let _written =
        create_directory_all(runs.directory <> "/new")
        |> try(fn(_made) { write(path, "{}") })
        |> try(fn(_written) { set_permissions_octal(path, 0o000) })

      // Act
      let actual_value =
        recorder.recorder(file: path)
        |> start_recorder

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(RecordingNotRead(path:, reason: Eacces))
      |> or_fail_with("Expected the file not read")
    }),
    it("record mode under a file fails to start", fn(runs: RecordedRuns) {
      // Arrange
      let path = first_path(runs, "all") <> "/under/recording.json"

      // Act
      let actual_value =
        recorder.recorder(file: path)
        |> mode(Record)
        |> start_recorder

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(RecordingNotWritten(path:, reason: Enotdir))
      |> or_fail_with("Expected the directory not made")
    }),
    it(
      "a recording that cannot be written fails the request",
      fn(runs: RecordedRuns) {
        // Arrange
        let path = new_path(runs, "blocked")

        // Act
        let actual_value =
          recorder.recorder(file: path)
          |> mode(Record)
          |> should
          |> run_with_recorder(server_pools.config(server_port), fn(connection) {
            let _blocked =
              delete(path)
              |> try(fn(_deleted) { create_directory(path) })
            select_series(connection)
          })

        // Assert
        actual_value
        |> be_error()
        |> have_cause()
        |> have_reason()
        |> be_equal(RecordingNotWritten(path:, reason: Eisdir))
        |> or_fail_with("Expected the file that could not be written")
      },
    ),
    it(
      "a secret column that its codec cannot write fails the request",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          recorder.recorder(file: new_path(runs, "token"))
          |> mode(Record)
          |> should
          |> run_with_recorder(
            server_pools.config(server_port)
              |> add_secret_column("token", codec.int, with: 1),
            read_token,
          )

        // Assert
        actual_value
        |> be_error()
        |> have_cause()
        |> have_reason()
        |> be_equal(SecretColumnNotReplaced(
          column: "token",
          reason: "the codec int does not take the type text",
        ))
        |> or_fail_with("Expected the secret column refused")
      },
    ),
    it(
      "a recorder in Record mode saves the queries of a supervised pool",
      fn(runs: RecordedRuns) {
        // Arrange
        let path = new_path(runs, "supervised")
        let pool_name = create_pool_name("recorded_pool")

        // Act
        let actual_value = {
          use test_recorder <- try(
            recorder.recorder(file: path)
            |> mode(Record)
            |> start_recorder
            |> map_error(inspect),
          )
          use pool_child <- try(
            server_pools.config(server_port)
            |> record(test_recorder)
            |> create_pool_child(name: pool_name)
            |> map_error(inspect),
          )
          new(OneForOne)
          |> add(pool_child)
          |> start
          |> replace_error("the supervisor did not start")
        }

        // Assert
        actual_value
        |> should
        |> be_ok()
        |> run_and_stop_supervisor(fn() {
          let _rows = select_series(create_named_connection(pool_name))
          read(path)
        })
        |> be_ok()
        |> contain_string("generate_series")
        |> or_fail_with("Expected the request of the supervised pool saved")
      },
    ),
    it(
      "a supervised Playback pool answers through its name with no database",
      fn(runs: RecordedRuns) {
        // Arrange
        let pool_name = create_pool_name("played_pool")

        // Act
        let actual_value = start_supervised_playback(runs, "all", pool_name)

        // Assert
        actual_value
        |> should
        |> be_ok()
        |> run_and_stop_supervisor(fn() {
          select_series(create_named_connection(pool_name))
        })
        |> be_ok()
        |> be_equal("[1, 2, 3]")
        |> or_fail_with("Expected the recorded rows through the name")
      },
    ),
    it(
      "a supervised Playback pool answers again after its supervisor restarts it",
      fn(runs: RecordedRuns) {
        // Arrange
        let pool_name = create_pool_name("restarted_pool")
        let connection = create_named_connection(pool_name)

        // Act
        let actual_value =
          start_supervised_playback(runs, "identical", pool_name)

        // Assert
        actual_value
        |> should
        |> be_ok()
        |> run_and_stop_supervisor(fn() {
          use _series <- try(
            select_series(connection)
            |> map_error(inspect),
          )
          use Nil <- try(restart_named_pool(pool_name_to_hidden(pool_name)))
          count_array(connection)
          |> map_error(inspect)
        })
        |> be_ok()
        |> be_equal("3")
        |> or_fail_with("Expected the next recorded answer after the restart")
      },
    ),
    it(
      "a live copy_to stream goes through a normalizer as it is",
      fn(runs: RecordedRuns) {
        // Act
        let actual_value =
          recorder.recorder(file: new_path(runs, "live_copy"))
          |> mode(Passthrough)
          |> should
          |> run_with_recorder(
            server_pools.config(server_port)
              |> intercept(fn(request, next) {
                apply_normalizer(
                  request,
                  create_timestamp_normalizer(window_days: 1),
                  next,
                )
              }),
            read_series,
          )

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("[3, 2, 1]")
        |> or_fail_with("Expected the rows of the database")
      },
    ),
  ])
}
