import dream_postgres/config.{type Config}
import dream_postgres/error.{format_error}
import dream_postgres/listener.{type ListenerName, create_listener_child}
import gleam/otp/actor.{type Started}
import gleam/otp/static_supervisor.{type Supervisor, OneForOne, add, new, start}
import gleam/result.{map_error, replace_error, try}

/// Starts the app's supervisor with a listener under the name
/// `notifications`.
pub fn start_listener_supervisor(
  config: Config,
  notifications: ListenerName,
) -> Result(Started(Supervisor), String) {
  use listener_child <- try(
    create_listener_child(config, name: notifications)
    |> map_error(format_error),
  )
  new(OneForOne)
  |> add(listener_child)
  |> start
  |> replace_error("the supervisor did not start")
}
