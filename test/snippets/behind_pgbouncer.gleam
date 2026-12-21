import dream_postgres/config.{type Config, NoStatementCache, set_statement_cache}

/// Prepares each statement again for each run, with no name, because
/// PgBouncer in transaction mode can send the next transaction to another
/// server session.
pub fn behind_pgbouncer(config: Config) -> Config {
  config
  |> set_statement_cache(NoStatementCache)
}
