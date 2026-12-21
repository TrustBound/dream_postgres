import dream_errors.{type Error}
import dream_postgres/config.{type Config, NoStatementCache, set_statement_cache}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection, start_pool}

pub fn start_pool_without_statement_cache(
  config: Config,
) -> Result(Connection, Error(PostgresError)) {
  config
  |> set_statement_cache(NoStatementCache)
  |> start_pool
}
