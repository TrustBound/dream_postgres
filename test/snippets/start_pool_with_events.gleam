import dream_errors.{type Error}
import dream_postgres/config.{type Config, type PoolEvent, set_pool_events}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection, start_pool}
import gleam/erlang/process.{type Subject}

pub fn start_pool_with_events(
  config: Config,
  event_subject: Subject(PoolEvent),
) -> Result(Connection, Error(PostgresError)) {
  config
  |> set_pool_events(event_subject)
  |> start_pool
}
