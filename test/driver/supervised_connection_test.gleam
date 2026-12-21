//// A single-member public pool starts before its server. Inspect each
//// operation while the endpoint refuses connections, then start a
//// loopback forwarder and observe the query on that same pool.

import dream_errors.{type Error, get_cause}
import dream_postgres/boot_check.{
  command_check, load_schema_fingerprint, validate_queries,
}
import dream_postgres/codec.{field, int}
import dream_postgres/config.{
  type PoolEvent, ConnectFailed, Connected, set_pool_events, set_pool_size,
  set_reconnect_delays,
}
import dream_postgres/copy.{run_copy_from}
import dream_postgres/error.{type PostgresError, type Reason, ConnectionRefused}
import dream_postgres/pool.{
  type Connection, run_with_connection, start_pool, stop_pool,
}
import dream_postgres/query.{affected, one, query, run_sql}
import dream_postgres/row.{single}
import dream_postgres/table.{table}
import dream_test/context.{type Context, setup}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit_context.{describe, it}
import driver/fake_server.{free_port}
import driver/reconnect_server.{start_forwarder}
import driver/servers.{first_driver_server}
import fixtures/server_pools.{config}
import gleam/erlang/process.{new_subject, receive}
import gleam/result.{map_error, replace_error, try}
import gleam/string.{inspect}

type Refusals {
  Refusals(
    initial: Result(Reason, String),
    simple: Result(Reason, String),
    prepare: Result(Reason, String),
    extended: Result(Reason, String),
    hold: Result(Reason, String),
    copy: Result(Reason, String),
    schema: Result(Reason, String),
    rollback: Result(Reason, String),
  )
}

type LateServer {
  LateServer(
    pool: Connection,
    expected: Reason,
    early: Refusals,
    connected: PoolEvent,
    answer: Int,
  )
}

/// Every operation must retain the exact host and port of the refusal.
pub fn tests() -> TestSuite {
  describe("a supervised connection whose server is down", late_server_setup(), [
    check_failure(
      "tells ConnectFailed for its first attempt",
      fn(early: Refusals) { early.initial },
    ),
    check_failure("refuses a simple query before login", fn(early: Refusals) {
      early.simple
    }),
    check_failure("refuses a fresh prepare before login", fn(early: Refusals) {
      early.prepare
    }),
    check_failure("refuses an extended query before login", fn(early: Refusals) {
      early.extended
    }),
    check_failure(
      "cannot hold a settled session before login",
      fn(early: Refusals) { early.hold },
    ),
    check_failure("refuses a COPY before login", fn(early: Refusals) {
      early.copy
    }),
    check_failure("cannot read the schema before login", fn(early: Refusals) {
      early.schema
    }),
    check_failure("cannot issue a rollback before login", fn(early: Refusals) {
      early.rollback
    }),
    it("tells Connected once the server listens", fn(observed: LateServer) {
      // Act
      let event = observed.connected
      // Assert
      event
      |> should
      |> be_equal(Connected(0))
      |> or_fail_with("Expected the first successful connection")
    }),
    it("runs a request after its first login", fn(observed: LateServer) {
      // Act
      let value = observed.answer
      // Assert
      value
      |> should
      |> be_equal(17)
      |> or_fail_with("Expected a result from the server that just started")
    }),
  ])
}

fn check_failure(name, read) {
  it(name, fn(observed: LateServer) {
    // Act
    let failure = read(observed.early)
    // Assert
    failure
    |> should
    |> be_equal(Ok(observed.expected))
    |> or_fail_with("Expected the exact refused endpoint")
  })
}

fn late_server_setup() -> Context(LateServer) {
  setup(setup: start_before_server, teardown: stop_late_server)
}

fn start_before_server() {
  let port = free_port()
  let events = new_subject()
  use pool <- try(
    config(port)
    |> set_pool_size(1)
    |> set_pool_events(events)
    |> set_reconnect_delays(
      first_delay_milliseconds: 20,
      longest_delay_milliseconds: 100,
    )
    |> start_pool
    |> map_error(inspect),
  )
  watch_late_server(port, events, pool)
  |> map_error(fn(failure) {
    stop_pool(pool)
    failure
  })
}

fn watch_late_server(port, events, pool) {
  use first <- try(
    receive(events, 2000) |> replace_error("No initial pool event"),
  )
  let early =
    Refusals(
      first_error(first),
      read_failure(run_sql("SELECT 1", pool)),
      prepare_failure(pool),
      read_failure(affected(query("SELECT 1"), pool)),
      read_failure(run_with_connection(pool, run: run_sql("SELECT 1", _))),
      read_failure(run_copy_from(
        pool,
        into: table("items"),
        columns: ["n"],
        rows: [1],
        write: write_value,
      )),
      read_failure(load_schema_fingerprint(["items"], [], pool)),
      read_failure(run_sql("ROLLBACK", pool)),
    )
  use Nil <- try(start_forwarder(port, first_driver_server.port))
  use connected <- try(await_connection(events, 80))
  use answer <- try(
    one(query("SELECT 17"), single(int), pool) |> map_error(inspect),
  )
  let expected = error.ConnectFailed(ConnectionRefused("localhost", port))
  Ok(LateServer(pool:, expected:, early:, connected:, answer:))
}

fn first_error(event) {
  case event {
    ConnectFailed(0, failure) -> Ok(get_cause(failure).reason)
    other -> Error("Expected the first failure: " <> inspect(other))
  }
}

fn write_value(value) {
  [field(int, value)]
}

fn prepare_failure(pool) {
  case validate_queries([[command_check(query("SELECT 1"))]], pool) {
    Error([failure]) -> Ok(get_cause(failure).reason)
    other -> Error("Expected a single validation failure: " <> inspect(other))
  }
}

fn read_failure(result: Result(a, Error(PostgresError))) {
  case result {
    Error(failure) -> Ok(get_cause(failure).reason)
    Ok(_) -> Error("Operation succeeded without a server")
  }
}

fn await_connection(events, remaining) {
  case receive(events, 2000) {
    Ok(Connected(_) as event) -> Ok(event)
    Ok(_) if remaining > 0 -> await_connection(events, remaining - 1)
    other -> Error("No login event: " <> inspect(other))
  }
}

fn stop_late_server(outcome: LateServer) {
  stop_pool(outcome.pool)
  Ok(Nil)
}
