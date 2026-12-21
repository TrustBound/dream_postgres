import dream_errors.{type Error}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection, run_with_connection}
import dream_postgres/query.{run_sql}
import gleam/result.{flatten, try}

/// Runs the work on one connection that has a temporary table `api_keys`,
/// so the test leaves no table on the server.
pub fn with_api_keys_table(
  connection: Connection,
  run work: fn(Connection) -> Result(a, Error(PostgresError)),
) -> Result(a, Error(PostgresError)) {
  {
    use held <- run_with_connection(connection)
    use Nil <- try(run_sql(
      "CREATE TEMPORARY TABLE api_keys (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  owner int4 NOT NULL,
  token text NOT NULL,
  password_hash text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
)",
      held,
    ))
    work(held)
  }
  |> flatten
}
