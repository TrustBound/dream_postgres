import dream_postgres/config.{type Config, record}
import dream_postgres/error.{format_error}
import dream_postgres/pool.{type PoolName, create_pool_child}
import dream_postgres/recorder.{type Recorder}
import gleam/otp/actor.{type Started}
import gleam/otp/static_supervisor.{type Supervisor, OneForOne, add, new, start}
import gleam/result.{map_error, replace_error, try}
import snippets/app_config.{app_config}

/// Starts the app's supervisor with the pool of the app config under
/// `pool_name`. With a recorder in `Playback` mode, the pool has no
/// database, and `named_connection(pool_name)` answers from the recording.
pub fn start_app_supervisor(
  config: Config,
  test_recorder: Recorder,
  pool_name: PoolName,
) -> Result(Started(Supervisor), String) {
  use pool_child <- try(
    app_config(config)
    |> record(test_recorder)
    |> create_pool_child(name: pool_name)
    |> map_error(format_error),
  )
  new(OneForOne)
  |> add(pool_child)
  |> start
  |> replace_error("the supervisor did not start")
}
