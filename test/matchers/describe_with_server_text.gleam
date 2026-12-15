//// A matcher that describes a statement on a `server_text` connection
//// with the config of the chain.

import dream_errors.{type Error}
import dream_postgres/config.{type Config}
import dream_postgres/error.{type PostgresError}
import dream_postgres/server_text.{
  type Described, describe, start_connection, stop_connection,
}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}
import gleam/result

/// Start a `server_text` connection with the config, describe `sql` on
/// it, and stop it. The chain goes on with the description, or with the
/// error of the start or of the description.
///
/// ## Example
///
/// ```gleam
/// server_pools.config(first_driver_server.port)
/// |> should
/// |> describe_with_server_text(<<"SELECT 1 AS one":utf8>>)
/// |> be_ok()
/// ```
pub fn describe_with_server_text(
  result: MatchResult(Config),
  sql: BitArray,
) -> MatchResult(Result(Described, Error(PostgresError))) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(config) -> MatchOk(described(config, sql))
  }
}

fn described(
  config: Config,
  sql: BitArray,
) -> Result(Described, Error(PostgresError)) {
  use connection <- result.try(start_connection(config, options: ""))
  let description = describe(connection, sql)
  stop_connection(connection)
  description
}
