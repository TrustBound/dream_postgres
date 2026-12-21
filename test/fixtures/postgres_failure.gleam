//// Failures of the package, with a reason, for the tests of the mapping to
//// Dream errors.

import dream_errors.{type Error, Failed, map_cause}
import dream_postgres/error.{type PostgresError, type Reason, PostgresError}
import dream_postgres/pool.{add_connection_interceptor, stop_pool}
import dream_postgres/query.{type Query, affected, named, query}
import fixtures/no_database.{connection}
import gleam/option.{type Option, None, Some, unwrap}

/// The failure of the unnamed query `select 1` for `reason`.
///
/// ## Example
///
/// ```gleam
/// postgres_failure.with_reason(QueryTimeout)
/// // -> PostgresError(query_name: None, sql: Some("select 1"), reason: QueryTimeout)
/// ```
pub fn with_reason(reason: Reason) -> PostgresError {
  PostgresError(query_name: None, sql: Some("select 1"), reason:)
}

/// The Dream error of a failure for `reason` with no query, as an event or
/// a listener message of the client carries it.
///
/// ## Example
///
/// ```gleam
/// postgres_failure.without_query(PoolStopped)
/// // -> Unavailable("the pool is stopped", PostgresError(None, None, PoolStopped))
/// ```
pub fn without_query(reason: Reason) -> Error(PostgresError) {
  let failure = PostgresError(query_name: None, sql: None, reason:)
  run_refused_query(failure)
  |> map_cause(fn(mapped) { PostgresError(..mapped, sql: None) })
}

/// Return the shared error as an application receives it. A public
/// connection interceptor refuses the command with the given reason.
/// The normal query path assigns its name, SQL and Dream Errors kind.
pub fn run_refused_query(failure: PostgresError) -> Error(PostgresError) {
  let command = query(unwrap(failure.sql, "select 1"))
  let pool = connection()
  let result =
    affected(
      with_query_name(command, failure.query_name),
      add_connection_interceptor(pool, using: fn(_request, _next) {
        Error(failure.reason)
      }),
    )
  stop_pool(pool)
  case result {
    Error(rejected) -> rejected
    Ok(_) -> Failed("The query ran despite the refusal interceptor", failure)
  }
}

fn with_query_name(command: Query, name: Option(String)) -> Query {
  case name {
    None -> command
    Some(label) -> named(command, label)
  }
}
