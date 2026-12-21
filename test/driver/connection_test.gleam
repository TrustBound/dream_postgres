//// Public session tests. All observations come from application calls,
//// PostgreSQL or a loopback peer. The tests use no driver records.

import dream_postgres/config.{CacheStatements, NoStatementCache}
import dream_postgres/error.{
  ClosedAfterDeadline, ClosedByServer, ConnectionLost, ConnectionProcessDown,
  CopyStatementRefused, QueryTimeout, RequestNotWritable, ZeroByteInString,
}
import dream_postgres/raw.{ColumnDescription, Text}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import driver/cancel_gate.{CancelPassed, MainBytes}
import driver/server_prepare.{describe_on_stopped_connection}
import driver/servers.{type Server, driver_servers, first_driver_server}
import fixtures/connection_behavior.{
  read_abort, read_batch, read_cache, read_cancel, read_end, read_gated,
  read_interleaved, read_invalid, read_invalid_description, read_secure,
  read_stray, read_suspended, read_tree, read_version,
}
import fixtures/live_query.{
  after_input, after_rollback, bind_null, change_parameter, missing_table,
  read_notification, read_tags, run_session,
}
import fixtures/login_probe.{read_login_code}
import fixtures/member_health.{
  ServerTerminated, SocketClosed, SocketReset, read_idle_loss,
}
import fixtures/pool_faults.{read_lost_command, read_lost_statement}
import fixtures/reconnect.{read_prepared, read_restart}
import fixtures/session_faults.{
  read_bind_loss, read_catalog_exit, read_closed, read_idle_setting,
  read_keyless, read_prepare_loss, read_start_loss, read_unnamed_error,
}
import gleam/int.{to_string}
import gleam/list.{map}

/// A real PostgreSQL backend for every supported major version.
pub fn tests() -> TestSuite {
  describe("dream_postgres/internal/driver/connection", [
    group("sessions", map(driver_servers(), server_tests)),
    group("operation boundaries", boundary_tests()),
    group("process lifetime", process_tests()),
    group("statement cache", cache_tests()),
    group("request validation", validation_tests()),
  ])
}

fn boundary_tests() {
  [
    observation("closes a keyless session at the deadline", read_keyless, #(
      QueryTimeout(False),
      ConnectionLost(ClosedAfterDeadline),
    )),
    observation("accepts an idle ParameterStatus", read_idle_setting, 42),
    observation(
      "retains a server error from an unnamed Bind",
      read_unnamed_error,
      "22012",
    ),
    observation(
      "loses the process during a catalog lookup",
      read_catalog_exit,
      ConnectionProcessDown,
    ),
    observation(
      "loses the process before Bind",
      fn() { read_bind_loss(True) },
      ConnectionProcessDown,
    ),
    observation(
      "loses the socket before Bind",
      fn() { read_bind_loss(False) },
      ConnectionLost(ClosedByServer),
    ),
    observation(
      "loses the process before COPY",
      fn() { read_start_loss(True) },
      ConnectionProcessDown,
    ),
    observation(
      "loses the socket before COPY",
      fn() { read_start_loss(False) },
      ConnectionLost(ClosedByServer),
    ),
  ]
}

fn server_tests(server: Server) {
  let port = server.port
  group("PostgreSQL " <> to_string(server.version), [
    group("statements", query_tests(port, server.version)),
    group("transaction recovery", transaction_tests(port)),
    group("notices", notice_tests(port)),
    group("connection loss", loss_tests(port)),
    group("deadlines", deadline_tests(port)),
  ])
}

fn query_tests(port, version) {
  [
    observation(
      "reports the backend version",
      fn() { read_version(port) },
      version,
    ),
    observation(
      "checks a binary parameter over verified TLS without a deadline",
      fn() { read_secure(port) },
      42,
    ),
    observation("binds NULL", fn() { run_session(port, bind_null) }, [
      [Text(<<"t">>)],
    ]),
    observation(
      "reports the server error for a missing table",
      fn() { run_session(port, missing_table) },
      "42P01",
    ),
    observation(
      "checks a rejected password",
      fn() { read_login_code(port, "dream", "wrong") },
      "28P01",
    ),
    observation(
      "preserves command tags and counts",
      fn() {
        run_session(port, read_tags(
          "CREATE TEMP TABLE sample (n int); INSERT INTO sample VALUES (1),(2); SELECT n FROM sample",
          _,
        ))
      },
      [#("CREATE TABLE", 0), #("INSERT 0 2", 2), #("SELECT 2", 2)],
    ),
    observation(
      "keeps a SET on the same backend",
      fn() { run_session(port, change_parameter) },
      "driver test",
    ),
    observation(
      "counts statements before a refused export and recovers",
      fn() { read_batch(port, "SELECT 1; COPY (SELECT 2) TO STDOUT") },
      #(CopyStatementRefused(1), [#("SELECT 1", 1)]),
    ),
    observation(
      "can query the destination after a refused import",
      fn() { run_session(port, after_input) },
      0,
    ),
  ]
}

fn transaction_tests(port) {
  [
    observation(
      "recognizes that COMMIT rolled back an aborted transaction",
      fn() { read_abort(port, "COMMIT") },
      #(True, "22012", "25P02", [#("ROLLBACK", 0)]),
    ),
    observation(
      "preserves the rejection until ROLLBACK",
      fn() { read_abort(port, "ROLLBACK") },
      #(True, "22012", "25P02", [#("ROLLBACK", 0)]),
    ),
    observation(
      "reuses the backend after rollback",
      fn() { run_session(port, after_rollback) },
      1,
    ),
  ]
}

fn notice_tests(port) {
  [
    observation(
      "retains the rewrite notice, detail and pg_class origin",
      fn() { read_tree(port) },
      #(#(<<"rewritten parse tree:">>, True), [
        ColumnDescription(<<"relname">>, 19, -1, 1259, 2),
      ]),
    ),
    observation(
      "retains each notice and row in order",
      fn() { read_interleaved(port) },
      #(["row 1", "row 2", "row 3"], [1, 2, 3]),
    ),
    observation(
      "receives notifications on a listener",
      fn() { read_notification(port) },
      #("query_jobs", "done"),
    ),
  ]
}

fn loss_tests(port) {
  [
    loss_test("an idle socket closes", port, SocketClosed),
    loss_test("an idle socket resets", port, SocketReset),
    loss_test("the administrator ends an idle session", port, ServerTerminated),
    observation(
      "runs a query after a backend restart",
      fn() { read_restart(port, "SELECT 42") },
      42,
    ),
    observation(
      "prepares the statement on the new server",
      fn() { read_prepared(port) },
      [[Text(<<"SELECT 42">>)]],
    ),
  ]
}

fn loss_test(name, port, kind) {
  observation(name, fn() { read_idle_loss(port, kind) }, #(kind, True))
}

fn deadline_tests(port) {
  [
    observation(
      "cancels and serves the next query on the same backend",
      fn() { read_cancel(port) },
      #(QueryTimeout(True), True),
    ),
    observation(
      "admits the waiting query only after cancellation",
      fn() { read_gated(port) },
      #(QueryTimeout(False), [CancelPassed, MainBytes]),
    ),
  ]
}

fn process_tests() {
  [
    observation(
      "sends Terminate when the application closes",
      fn() { read_end(False) },
      <<"X", 4:32>>,
    ),
    observation(
      "sends Terminate when the owner exits",
      fn() { read_end(True) },
      <<"X", 4:32>>,
    ),
    observation("ignores a non-socket message", read_stray, "working"),
    observation(
      "a suspended session cannot answer",
      read_suspended,
      QueryTimeout(False),
    ),
    observation(
      "a stopped checkout refuses a query",
      read_lost_statement,
      ConnectionProcessDown,
    ),
    observation(
      "a stopped checkout refuses simple SQL",
      read_lost_command,
      ConnectionProcessDown,
    ),
    observation(
      "a stopped session refuses a description",
      fn() { describe_on_stopped_connection(first_driver_server.port) },
      ConnectionProcessDown,
    ),
  ]
}

fn cache_tests() {
  let port = first_driver_server.port
  [
    observation(
      "uses one cached statement for two executions",
      fn() { read_cache(port, True) },
      [[Text(<<"dream_postgres_1 2">>)]],
    ),
    observation(
      "stores no statement in unnamed mode",
      fn() { read_cache(port, False) },
      [],
    ),
    observation(
      "loses a named prepare after sending the full request",
      fn() { read_prepare_loss(CacheStatements(32)) },
      ConnectionLost(ClosedByServer),
    ),
    observation(
      "loses an unnamed prepare after sending the full request",
      fn() { read_prepare_loss(NoStatementCache) },
      ConnectionLost(ClosedByServer),
    ),
    observation(
      "a closed connection loses a named prepare",
      fn() { read_closed(port, CacheStatements(1)) },
      ConnectionLost(ClosedByServer),
    ),
    observation(
      "a closed connection loses an unnamed prepare",
      fn() { read_closed(port, NoStatementCache) },
      ConnectionLost(ClosedByServer),
    ),
  ]
}

fn validation_tests() {
  let port = first_driver_server.port
  let reason = RequestNotWritable(ZeroByteInString("query"))
  [
    observation(
      "rejects invalid cached SQL before sending",
      fn() { read_invalid(port, True) },
      #(reason, reason, "working"),
    ),
    observation(
      "rejects invalid unnamed SQL before sending",
      fn() { read_invalid(port, False) },
      #(reason, reason, "working"),
    ),
    observation(
      "rejects a description with an embedded zero",
      fn() { read_invalid_description(port) },
      reason,
    ),
  ]
}

fn observation(name, run, expected) {
  it(name, fn() {
    // Act
    let actual = run()
    // Assert
    actual
    |> should
    |> be_equal(Ok(expected))
    |> or_fail_with("Expected " <> name)
  })
}
