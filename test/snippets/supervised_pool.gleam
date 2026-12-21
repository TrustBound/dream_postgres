import dream_errors.{type Error}
import dream_postgres/codec.{text}
import dream_postgres/config.{type Config}
import dream_postgres/error.{type PostgresError, format_error}
import dream_postgres/pool.{
  type PoolName, create_named_connection, create_pool_child,
}
import dream_postgres/query.{one, query}
import dream_postgres/row.{single}
import gleam/otp/actor.{type Started}
import gleam/otp/static_supervisor.{type Supervisor, OneForOne, add, new, start}
import gleam/result.{map_error, replace_error, try}

/// Starts the app's supervisor with the pool under it. The pool runs
/// under `pool_name`, also after a restart.
pub fn start_supervisor(
  config: Config,
  pool_name: PoolName,
) -> Result(Started(Supervisor), String) {
  use pool_child <- try(
    create_pool_child(config, name: pool_name)
    |> map_error(format_error),
  )
  new(OneForOne)
  |> add(pool_child)
  |> start
  |> replace_error("the supervisor did not start")
}

/// Any process can reach the pool by its name.
pub fn current_database(
  pool_name: PoolName,
) -> Result(String, Error(PostgresError)) {
  "SELECT current_database()"
  |> query
  |> one(single(text), create_named_connection(pool_name))
}
