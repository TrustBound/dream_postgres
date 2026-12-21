//// Proves a supervised connection whose server is down when it starts: it
//// stays up, refuses each kind of request as not connected, and connects
//// once the server listens.

import dream_postgres/internal/driver/connection.{supervised}
import dream_postgres/internal/driver/connection/backoff.{Backoff}
import dream_postgres/internal/driver/connection/call.{type Connection}
import dream_postgres/internal/driver/connection/copy_caller.{copy_from}
import dream_postgres/internal/driver/connection/event.{
  type ConnectionEvent, ConnectFailed, Connected, TransportRefused,
}
import dream_postgres/internal/driver/connection/extended_query.{
  load_built_in_types, prepare, run,
}
import dream_postgres/internal/driver/connection/outcome.{type Outcome}
import dream_postgres/internal/driver/connection/request_failure.{
  type ChunkError, type CopyError, type FixedStatementError, type PrepareError,
  type RunError, type SettleError, type SimpleQueryError, CopyNotConnected,
  FixedStatementNotConnected, PrepareNotConnected, RunNotConnected,
  SettleNotConnected, SimpleQueryNotConnected,
}
import dream_postgres/internal/driver/connection/settings.{ConnectionConfig}
import dream_postgres/internal/driver/connection/simple_query.{
  run_simple_query, run_transaction_rollback,
}
import dream_postgres/internal/driver/connection/statement.{statement}
import dream_postgres/internal/driver/connection/status.{
  get_settled_transaction_status,
}
import dream_postgres/internal/driver/deadline.{Within}
import dream_postgres/internal/driver/message.{type TransactionStatus}
import dream_postgres/internal/driver/transport.{ConnectRefused}
import dream_postgres/raw.{type StatementDescription}
import dream_test/context.{type Context, setup}
import dream_test/matchers.{be_equal, be_error, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit_context.{describe, it}
import driver/fake_server.{free_port}
import driver/reconnect_server.{
  next_event_after_failed_connects, start_forwarder,
}
import driver/server_connection.{connection_config, next_event, stop_connection}
import driver/servers.{first_driver_server}
import fixtures/backoff_strategies.{capped_delay}
import fixtures/copy_callbacks.{send_nothing}
import fixtures/identity_sink.{identity_sink}
import gleam/erlang/process.{type Subject, new_subject}
import gleam/option.{Some}
import gleam/result.{map_error, try}
import gleam/string.{inspect}

/// What a supervised connection did before and after its server listened.
type LateServer {
  LateServer(
    connection: Connection(String),
    first_event: Result(ConnectionEvent(String), Nil),
    early_simple_query: Result(List(Outcome(String)), SimpleQueryError(String)),
    early_prepare: Result(StatementDescription(String), PrepareError(String)),
    early_run: Result(Outcome(String), RunError(String)),
    early_settle: Result(TransactionStatus, SettleError(String)),
    early_copy: Result(Int, CopyError(ChunkError(String), String)),
    early_fixed_statement_run: Result(
      Outcome(String),
      FixedStatementError(String),
    ),
    early_fixed_statement_simple_query: Result(
      List(Outcome(String)),
      FixedStatementError(String),
    ),
    connected_event: Result(ConnectionEvent(String), Nil),
    late_request: Result(List(Outcome(String)), SimpleQueryError(String)),
  )
}

/// The tests of a supervised connection that starts with its server down.
pub fn tests() -> TestSuite {
  describe("a supervised connection whose server is down", late_server_setup(), [
    it("tells ConnectFailed for its first attempt", fn(outcome: LateServer) {
      // Act
      let actual_value = outcome.first_event

      // Assert
      actual_value
      |> should
      |> be_equal(Ok(ConnectFailed(TransportRefused(ConnectRefused))))
      |> or_fail_with("Expected ConnectFailed")
    }),
    it(
      "refuses a simple query with SimpleQueryNotConnected before its first login",
      fn(outcome: LateServer) {
        // Act
        let actual_value = outcome.early_simple_query

        // Assert
        actual_value
        |> should
        |> be_error
        |> be_equal(SimpleQueryNotConnected(TransportRefused(ConnectRefused)))
        |> or_fail_with("Expected SimpleQueryNotConnected")
      },
    ),
    it(
      "refuses a prepare with PrepareNotConnected before its first login",
      fn(outcome: LateServer) {
        // Act
        let actual_value = outcome.early_prepare

        // Assert
        actual_value
        |> should
        |> be_error
        |> be_equal(PrepareNotConnected(TransportRefused(ConnectRefused)))
        |> or_fail_with("Expected PrepareNotConnected")
      },
    ),
    it(
      "refuses a run with RunNotConnected before its first login",
      fn(outcome: LateServer) {
        // Act
        let actual_value = outcome.early_run

        // Assert
        actual_value
        |> should
        |> be_error
        |> be_equal(RunNotConnected(TransportRefused(ConnectRefused)))
        |> or_fail_with("Expected RunNotConnected")
      },
    ),
    it(
      "refuses a settled status with SettleNotConnected before its first login",
      fn(outcome: LateServer) {
        // Act
        let actual_value = outcome.early_settle

        // Assert
        actual_value
        |> should
        |> be_error
        |> be_equal(SettleNotConnected(TransportRefused(ConnectRefused)))
        |> or_fail_with("Expected SettleNotConnected")
      },
    ),
    it(
      "refuses a COPY with CopyNotConnected before its first login",
      fn(outcome: LateServer) {
        // Act
        let actual_value = outcome.early_copy

        // Assert
        actual_value
        |> should
        |> be_error
        |> be_equal(CopyNotConnected(TransportRefused(ConnectRefused)))
        |> or_fail_with("Expected CopyNotConnected")
      },
    ),
    it(
      "refuses a fixed statement run with FixedStatementNotConnected before its first login",
      fn(outcome: LateServer) {
        // Act
        let actual_value = outcome.early_fixed_statement_run

        // Assert
        actual_value
        |> should
        |> be_error
        |> be_equal(
          FixedStatementNotConnected(TransportRefused(ConnectRefused)),
        )
        |> or_fail_with("Expected FixedStatementNotConnected")
      },
    ),
    it(
      "refuses a fixed statement simple query with FixedStatementNotConnected before its first login",
      fn(outcome: LateServer) {
        // Act
        let actual_value = outcome.early_fixed_statement_simple_query

        // Assert
        actual_value
        |> should
        |> be_error
        |> be_equal(
          FixedStatementNotConnected(TransportRefused(ConnectRefused)),
        )
        |> or_fail_with("Expected FixedStatementNotConnected")
      },
    ),
    it("tells Connected once the server listens", fn(outcome: LateServer) {
      // Act
      let actual_value = outcome.connected_event

      // Assert
      actual_value
      |> should
      |> be_equal(Ok(Connected))
      |> or_fail_with("Expected Connected")
    }),
    it("runs a request after its first login", fn(outcome: LateServer) {
      // Act
      let actual_value = outcome.late_request

      // Assert
      actual_value
      |> should
      |> be_ok
      |> or_fail_with("Expected the request to run")
    }),
  ])
}

fn late_server_setup() -> Context(LateServer) {
  setup(setup: start_before_server, teardown: stop_late_server)
}

fn start_before_server() -> Result(LateServer, String) {
  let port = free_port()
  let events = new_subject()
  use config <- try(connection_config(port))
  let config =
    ConnectionConfig(
      ..config,
      reconnect: Backoff(10, 100, capped_delay),
      events: Some(identity_sink(events)),
    )
  use started <- try(supervised(config).start() |> map_error(inspect))
  watch_late_server(port, events, started.data)
  |> map_error(fn(error) {
    connection.stop(started.data)
    error
  })
}

fn watch_late_server(
  port: Int,
  events: Subject(ConnectionEvent(String)),
  connection: Connection(String),
) -> Result(LateServer, String) {
  let first_event = next_event(events)
  let early_simple_query =
    run_simple_query(statement("SELECT 1"), Within(5000), connection)
  let early_prepare = prepare(statement("SELECT 1"), Within(5000), connection)
  let early_run = run(statement("SELECT 1"), [], [], Within(5000), connection)
  let early_settle = get_settled_transaction_status(Within(5000), connection)
  let early_copy =
    copy_from(
      statement("COPY items FROM STDIN"),
      Within(5000),
      connection,
      run: send_nothing,
    )
  let early_fixed_statement_run = load_built_in_types(Within(5000), connection)
  let early_fixed_statement_simple_query =
    run_transaction_rollback(Within(5000), connection)
  use Nil <- try(start_forwarder(port, first_driver_server.port))
  let connected_event = next_event_after_failed_connects(events)
  let late_request =
    run_simple_query(statement("SELECT 1"), Within(5000), connection)
  Ok(LateServer(
    connection:,
    first_event:,
    early_simple_query:,
    early_prepare:,
    early_run:,
    early_settle:,
    early_copy:,
    early_fixed_statement_run:,
    early_fixed_statement_simple_query:,
    connected_event:,
    late_request:,
  ))
}

fn stop_late_server(outcome: LateServer) -> Result(Nil, String) {
  stop_connection(outcome.connection)
}
