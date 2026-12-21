import dream_errors.{type Error}
import dream_postgres/config.{type Config}
import dream_postgres/error.{type PostgresError}
import dream_postgres/listener.{
  type ListenMessage, type Listener, type Subscription, listen, start_listener,
}
import gleam/erlang/process.{type Subject}
import gleam/result.{try}

/// Starts a listener and subscribes the subject to the channel `jobs`.
pub fn listen_for_jobs(
  config: Config,
  jobs: Subject(ListenMessage),
) -> Result(#(Listener, Subscription), Error(PostgresError)) {
  use listener <- try(start_listener(config))
  use subscription <- try(listen(listener, "jobs", jobs))
  Ok(#(listener, subscription))
}
