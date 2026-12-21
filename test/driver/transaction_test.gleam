//// Observe transaction state through PostgreSQL, the public commit
//// reason and the SQLSTATE of the first error in a failed transaction.

import dream_errors.{type Error, Failed, get_cause, map_cause}
import dream_postgres/config.{set_pool_size}
import dream_postgres/error.{
  type PostgresError, CommitRolledBack, CopyStatementRefused, PostgresError,
  get_sql_state,
}
import dream_postgres/pool.{start_pool, stop_pool}
import dream_postgres/query.{affected, query, run_sql}
import dream_postgres/sql_state.{
  DivisionByZero, InFailedSqlTransaction, NoActiveSqlTransaction,
}
import dream_postgres/transaction.{run_transaction, transaction}
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import driver/proxy.{Simple}
import driver/servers.{first_driver_server}
import fixtures/query_peer.{run_script}
import fixtures/server_pools.{config}
import gleam/option.{None, Some}
import gleam/result.{map_error, try}
import gleam/string.{inspect}

type TestCause {
  Database(PostgresError)
  UnexpectedSuccess
  RollbackFailed(String, PostgresError)
}

/// A real session and an isolated peer for a rollback without a report.
pub fn tests() -> TestSuite {
  describe("the transaction state on one connection", [
    it("starts idle, so there is no transaction for a savepoint", fn() {
      // Act
      let result = with_pool(read_idle)
      // Assert
      result
      |> should
      |> be_ok
      |> be_equal(Some(NoActiveSqlTransaction))
      |> or_fail_with("Expected SQLSTATE 25P01 outside a transaction")
    }),
    check_commit("starts with no error", run_select),
    check_commit(
      "keeps the transaction after an extended statement",
      after_extended,
    ),
    check_rollback(
      "keeps the error that aborted the transaction",
      fail_extended,
    ),
    check_rollback(
      "keeps the first error while the transaction stays failed",
      fail_twice,
    ),
    it("clears the error when the transaction ends", fn() {
      // Act
      let result = with_pool(after_rollback)
      // Assert
      result
      |> should
      |> be_equal(Ok(Nil))
      |> or_fail_with("Expected a fresh transaction after the rollback")
    }),
    check_commit(
      "clears the error after a rollback to a savepoint",
      restore_savepoint,
    ),
    check_rollback("keeps the error of a refused COPY", fail_copy),
    check_rollback("keeps the error that aborted a simple query", fail_simple),
    check_commit(
      "keeps the transaction after successful simple SQL",
      after_simple,
    ),
    it("reports no cause when the server marks failure without an error", fn() {
      // Arrange
      let steps = [
        Simple(<<"C", 10:32, "BEGIN", 0, "Z", 5:32, "T">>),
        Simple(<<"C", 13:32, "SELECT 0", 0, "Z", 5:32, "E">>),
        Simple(<<"C", 13:32, "ROLLBACK", 0, "Z", 5:32, "I">>),
      ]
      // Act
      let result = run_script(steps, read_rollback(run_select, _))
      // Assert
      result
      |> should
      |> be_ok
      |> be_equal(Ok(None))
      |> or_fail_with("Expected CommitRolledBack with no report")
    }),
  ])
}

fn check_commit(name, run) {
  it(name, fn() {
    // Act
    let result = with_pool(check_success(run, _))
    // Assert
    result |> should |> be_equal(Ok(Nil)) |> or_fail_with("Expected COMMIT")
  })
}

fn check_rollback(name, run) {
  it(name, fn() {
    // Act
    let result = with_pool(read_rollback(run, _))
    // Assert
    result
    |> should
    |> be_equal(Ok(Some(DivisionByZero)))
    |> or_fail_with("Expected COMMIT to report the original division error")
  })
}

fn with_pool(run) {
  use pool <- try(
    config(first_driver_server.port)
    |> set_pool_size(1)
    |> start_pool
    |> map_error(inspect),
  )
  let result = run(pool)
  stop_pool(pool)
  result
}

fn read_idle(pool) {
  case run_sql("SAVEPOINT outside", pool) {
    Error(failure) -> Ok(get_sql_state(failure))
    Ok(Nil) -> Error("A new session already had a transaction")
  }
}

fn execute(run, pool) {
  transaction(pool, database: Database, rollback_also_failed: handle_rollback)
  |> run_transaction(run)
}

fn handle_rollback(step_error, database_error) {
  RollbackFailed(inspect(step_error), database_error)
}

fn check_success(run, pool) {
  execute(run, pool) |> map_error(inspect)
}

fn read_rollback(run, pool) {
  case execute(run, pool) {
    Error(failure) -> read_cause(get_cause(failure))
    Ok(_) -> Error("Expected PostgreSQL to roll back the transaction")
  }
}

fn read_cause(cause) {
  case cause {
    Database(PostgresError(reason: CommitRolledBack(None), ..)) -> Ok(None)
    Database(PostgresError(reason: CommitRolledBack(Some(report)), ..)) ->
      Ok(Some(report.sql_state))
    other -> Error(inspect(other))
  }
}

fn after_rollback(pool) {
  use cause <- try(read_rollback(fail_extended, pool))
  case cause {
    Some(DivisionByZero) -> check_success(run_select, pool)
    other -> Error("Unexpected previous transaction: " <> inspect(other))
  }
}

fn run_select(pool) {
  run_sql("SELECT 1", pool) |> map_error(map_cause(_, Database))
}

fn after_extended(pool) {
  use _count <- try(
    affected(query("SELECT 1"), pool) |> map_error(map_cause(_, Database)),
  )
  run_sql("SAVEPOINT after_extended; RELEASE SAVEPOINT after_extended", pool)
  |> map_error(map_cause(_, Database))
}

fn after_simple(pool) {
  use Nil <- try(run_select(pool))
  run_sql("SAVEPOINT after_simple; RELEASE SAVEPOINT after_simple", pool)
  |> map_error(map_cause(_, Database))
}

// Returning success after a checked error deliberately requests COMMIT
// from the driver. The server rolls it back and the public cause must
// carry the first failure, even when a later statement raised 25P02.
fn fail_extended(pool) {
  check_failure(affected(query("SELECT 1 / 0"), pool), DivisionByZero)
}

fn fail_simple(pool) {
  check_failure(run_sql("SELECT 1; SELECT 1 / 0", pool), DivisionByZero)
}

fn fail_twice(pool) {
  use Nil <- try(fail_extended(pool))
  check_failure(run_sql("SELECT 1", pool), InFailedSqlTransaction)
}

fn check_failure(result, expected) {
  case result {
    Error(failure) -> check_code(failure, expected)
    Ok(_) -> missing_error()
  }
}

fn missing_error() {
  Error(Failed("The invalid SQL unexpectedly succeeded", UnexpectedSuccess))
}

fn check_code(failure, expected) {
  case get_sql_state(failure) == Some(expected) {
    True -> Ok(Nil)
    False -> Error(map_cause(failure, Database))
  }
}

fn restore_savepoint(pool) {
  use Nil <- try(
    run_sql("SAVEPOINT before_error", pool) |> map_error(map_cause(_, Database)),
  )
  use Nil <- try(fail_extended(pool))
  use Nil <- try(
    run_sql("ROLLBACK TO SAVEPOINT before_error", pool)
    |> map_error(map_cause(_, Database)),
  )
  run_select(pool)
}

fn fail_copy(pool) {
  let command =
    query("COPY (SELECT 1 / n FROM generate_series(2,0,-1) AS n) TO STDOUT")
  case affected(command, pool) {
    Error(failure) -> check_refusal(failure)
    Ok(_) -> missing_error()
  }
}

fn check_refusal(failure: Error(PostgresError)) {
  case get_cause(failure).reason {
    CopyStatementRefused(0) -> Ok(Nil)
    _ -> Error(map_cause(failure, Database))
  }
}
