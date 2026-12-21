//// Verify query behavior on a SCRAM-authenticated connection to each
//// server. Each failure and recovery pair uses the same checked-out client.

import dream_postgres/error.{CopyStatementRefused}
import dream_postgres/raw.{
  Binary, ColumnDescription, CommandResult, ParameterDescription,
  StatementDescription, Text,
}
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import driver/servers.{type Server, driver_servers}
import fixtures/live_query.{
  abort_transaction, after_error, after_input, after_rollback, bind_null,
  change_parameter, describe_classes, missing_table, read_cells, read_notices,
  read_notification, read_tags, refuse_input, refuse_output, run_session,
}
import gleam/int.{to_string}
import gleam/list.{map}

/// The same observations on every supported server version.
pub fn tests() -> TestSuite {
  describe(
    "running queries on real servers",
    map(driver_servers(), server_tests),
  )
}

fn server_tests(server: Server) {
  group("PostgreSQL " <> to_string(server.version), [
    it("prepares a statement and describes it before any Bind", fn() {
      // Act
      let actual = describe_classes(server.port)
      // Assert
      actual
      |> should
      |> be_ok
      |> be_equal(
        StatementDescription(
          [ParameterDescription(23), ParameterDescription(19)],
          [
            ColumnDescription(<<"n">>, 23, -1, 0, 0),
            ColumnDescription(<<"relname">>, 19, -1, 1259, 2),
          ],
        ),
      )
      |> or_fail_with("Expected the two parameter and column types before Bind")
    }),
    it("runs a prepared statement with binary and text cells", fn() {
      // Act
      let actual = run_session(server.port, read_cells)
      // Assert
      actual
      |> should
      |> be_ok
      |> be_equal(CommandResult(
        [[Binary(<<7:32>>), Text(<<"pg_class">>)]],
        "SELECT 1",
        1,
      ))
      |> or_fail_with("Expected one binary and one text cell")
    }),
    it("binds a NULL parameter", fn() {
      // Act
      let actual = run_session(server.port, bind_null)
      // Assert
      actual
      |> should
      |> be_ok
      |> be_equal([[Text(<<"t">>)]])
      |> or_fail_with("Expected IS NULL to return true")
    }),
    it("runs a simple query and gives one result for each statement", fn() {
      // Act
      let actual =
        run_session(server.port, read_tags(
          "CREATE TEMP TABLE t (id int); INSERT INTO t VALUES (1), (2); SELECT id FROM t ORDER BY id",
          _,
        ))
      // Assert
      actual
      |> should
      |> be_ok
      |> be_equal([#("CREATE TABLE", 0), #("INSERT 0 2", 2), #("SELECT 2", 2)])
      |> or_fail_with("Expected the statement tags and affected counts")
    }),
    it("gives the SQLSTATE of an error in the extended protocol", fn() {
      // Act
      let actual = run_session(server.port, missing_table)
      // Assert
      actual
      |> should
      |> be_ok
      |> be_equal("42P01")
      |> or_fail_with("Expected undefined_table")
    }),
    it("stays usable after an error in the extended protocol", fn() {
      // Act
      let actual =
        run_session(server.port, after_error(missing_table, "42P01", _))
      // Assert
      actual
      |> should
      |> be_ok
      |> be_equal([#("SELECT 1", 1)])
      |> or_fail_with("Expected SELECT to work after the missing relation")
    }),
    it("keeps the error that aborted a transaction", fn() {
      // Act
      let actual = run_session(server.port, abort_transaction)
      // Assert
      actual
      |> should
      |> be_ok
      |> be_equal("22012")
      |> or_fail_with("Expected the original division error at commit")
    }),
    it("keeps the error that aborted a transaction until the rollback", fn() {
      // Act
      let actual = run_session(server.port, after_rollback)
      // Assert
      actual
      |> should
      |> be_ok
      |> be_equal(1)
      |> or_fail_with("Expected SELECT to succeed after the rollback")
    }),
    it("gives back each notice", fn() {
      // Act
      let actual = read_notices(server.port)
      // Assert
      actual
      |> should
      |> be_ok
      |> be_equal(["first", "second"])
      |> or_fail_with("Expected both notices in order")
    }),
    it("gives back each parameter change", fn() {
      // Act
      let actual = run_session(server.port, change_parameter)
      // Assert
      actual
      |> should
      |> be_ok
      |> be_equal("driver test")
      |> or_fail_with("Expected the new application name")
    }),
    it("gives back each notification", fn() {
      // Act
      let actual = read_notification(server.port)
      // Assert
      actual
      |> should
      |> be_ok
      |> be_equal(#("query_jobs", "done"))
      |> or_fail_with("Expected the channel and payload")
    }),
    it("refuses COPY TO STDOUT", fn() {
      // Act
      let actual = run_session(server.port, refuse_output)
      // Assert
      actual
      |> should
      |> be_ok
      |> be_equal(CopyStatementRefused(0))
      |> or_fail_with("Expected COPY TO to be refused before any statement")
    }),
    it("refuses COPY TO STDOUT and stays usable", fn() {
      // Act
      let actual =
        run_session(server.port, after_error(
          refuse_output,
          CopyStatementRefused(0),
          _,
        ))
      // Assert
      actual
      |> should
      |> be_ok
      |> be_equal([#("SELECT 1", 1)])
      |> or_fail_with("Expected a successful SELECT after COPY TO")
    }),
    it("refuses COPY FROM STDIN with the server's answer to CopyFail", fn() {
      // Act
      let actual = run_session(server.port, refuse_input)
      // Assert
      actual
      |> should
      |> be_ok
      |> be_equal("57014")
      |> or_fail_with("Expected query_canceled after CopyFail")
    }),
    it("refuses COPY FROM STDIN and stays usable", fn() {
      // Act
      let actual = run_session(server.port, after_input)
      // Assert
      actual
      |> should
      |> be_ok
      |> be_equal(0)
      |> or_fail_with("Expected the session to retain an empty temporary table")
    }),
  ])
}
