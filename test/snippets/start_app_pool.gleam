import dream_errors.{type Error}
import dream_postgres/config.{
  database, default_config, host, password, set_pool_size, user,
}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection, start_pool}

pub fn start_app_pool(
  app_password: String,
) -> Result(Connection, Error(PostgresError)) {
  default_config()
  |> host("localhost")
  |> database("app")
  |> user("app")
  |> password(app_password)
  |> set_pool_size(15)
  |> start_pool
}
