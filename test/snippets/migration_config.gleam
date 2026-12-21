import dream_postgres/config.{type Config, NoTimeout, set_query_timeout}

/// The config of the pool that runs the migrations: a migration such as
/// `CREATE INDEX CONCURRENTLY` can take far longer than a query of the
/// app.
pub fn migration_config(config: Config) -> Config {
  config
  |> set_query_timeout(NoTimeout)
}
