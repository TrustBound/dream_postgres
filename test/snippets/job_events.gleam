import dream_errors.{type Error}
import dream_postgres/error.{type PostgresError}
import dream_postgres/listener.{
  type ListenMessage, type ListenerName, named_listener, start_listener_monitor,
}
import gleam/erlang/process.{
  type Down, type Selector, type Subject, new_selector, select_map,
  select_specific_monitor,
}
import gleam/result.{try}

pub type JobEvent {
  JobMessage(message: ListenMessage)
  /// The registry of the listener ended, and every subscription with it.
  ListenerEnded(down: Down)
}

/// A selector of the messages of `jobs` and of the end of the listener's
/// registry.
pub fn job_events(
  notifications: ListenerName,
  jobs: Subject(ListenMessage),
) -> Result(Selector(JobEvent), Error(PostgresError)) {
  use monitor <- try(start_listener_monitor(named_listener(notifications)))
  new_selector()
  |> select_map(jobs, JobMessage)
  |> select_specific_monitor(monitor, ListenerEnded)
  |> Ok
}
