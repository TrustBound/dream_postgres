//// A matcher that runs work in a transaction on the pool of the chosen
//// version, and rolls the transaction back, so the work leaves nothing on
//// the server.

import dream_errors.{type Error, Failed, get_cause}
import dream_postgres/error.{
  type PostgresError, format_error, postgres_error_to_dream_error,
}
import dream_postgres/pool.{type Connection}
import dream_postgres/transaction.{run_transaction, transaction}
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import fixtures/server_pools.{type ServerPools, chosen}
import gleam/option.{Some}
import gleam/result

/// Why the transaction ended.
type Ending(a) {
  /// The work ran, and its value rolls the transaction back.
  WorkDone(value: a)
  /// The database failed.
  DatabaseFailed(error: PostgresError)
  /// The rollback after the work failed.
  RollbackFailed(work_error: Error(Ending(a)), rollback_error: PostgresError)
}

/// Run `work` in a transaction on the pool of the chosen version, and roll
/// the transaction back. A transaction that `work` starts runs as a
/// savepoint. The chain goes on with what `work` gave.
///
/// ## Example
///
/// ```gleam
/// pools
/// |> should
/// |> run_in_rolled_back_transaction(fn(held) {
///   run_sql("CREATE SCHEMA billing", held)
/// })
/// |> be_ok()
/// |> or_fail_with("Expected the schema in the transaction")
/// ```
pub fn run_in_rolled_back_transaction(
  result: MatchResult(ServerPools),
  work: fn(Connection) -> a,
) -> MatchResult(a) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(pools) -> run_with_pool(pools, work)
  }
}

fn roll_back(
  connection: Connection,
  run work: fn(Connection) -> a,
) -> MatchResult(a) {
  let ended =
    transaction(
      connection,
      database: DatabaseFailed,
      rollback_also_failed: RollbackFailed,
    )
    |> run_transaction(fn(held) {
      Error(Failed("rolled back", WorkDone(work(held))))
    })
  handle_rollback(ended)
}

fn not_run(reason: String) -> MatchResult(a) {
  MatchFailed(AssertionFailure(
    operator: "run_in_rolled_back_transaction",
    message: "",
    payload: Some(CustomMatcherFailure(
      actual: reason,
      description: "expected the work to run in a transaction",
    )),
  ))
}

fn run_with_pool(pools: ServerPools, work: fn(Connection) -> a) {
  case chosen(pools) {
    Ok(pool) -> roll_back(pool.connection, run: work)
    Error(reason) -> not_run(reason)
  }
}

fn handle_rollback(ended: Result(Nil, Error(Ending(a)))) {
  case result.map_error(ended, get_cause) {
    Error(WorkDone(value:)) -> MatchOk(value)
    Error(DatabaseFailed(error: failure)) ->
      not_run(format_error(postgres_error_to_dream_error(failure)))
    Error(RollbackFailed(rollback_error:, ..)) ->
      not_run(format_error(postgres_error_to_dream_error(rollback_error)))
    Ok(Nil) -> not_run("the transaction committed")
  }
}
