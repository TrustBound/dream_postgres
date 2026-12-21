//// The two low-level playback checks still require the driver handle.
//// Ordinary playback and restarts are covered by the supervised client.

import dream_postgres/internal/driver/pool
import dream_postgres/internal/driver/pool/pool_message.{type Pool}
import dream_postgres/internal/driver/pool/pool_settings.{PoolConfig}
import driver/server_connection.{connection_config}
import fixtures/supervisors.{stop_supervisor}
import gleam/erlang/process.{type Pid, new_name}
import gleam/option.{None}
import gleam/otp/static_supervisor.{OneForOne, add, new, start}
import gleam/result.{map_error, try}
import gleam/string.{inspect}

/// Test-owned supervisor with a single offline child.
pub type NamedPool {
  /// Direct handle used only by playback boundary tests.
  NamedPool(handle: Pool(Nil), supervisor: Pid)
}

/// Start the playback child without any database members.
pub fn start_pool_without_database(port: Int) -> Result(NamedPool, String) {
  use connection <- try(connection_config(port))
  let name = new_name("pool_test_without_database")
  let config =
    PoolConfig(
      connection:,
      health_check_interval_milliseconds: 60_000,
      health_check_deadline_milliseconds: 5000,
      rollback_deadline_milliseconds: 5000,
      shutdown_deadline_milliseconds: 5000,
      events: None,
      attachment: Nil,
    )
  use supervisor <- try(
    new(OneForOne)
    |> add(pool.supervised_without_database(config, name))
    |> start
    |> map_error(inspect),
  )
  Ok(NamedPool(pool.create_from_name(name), supervisor.pid))
}

/// Shut down the supervisor and wait for the child to exit.
pub fn stop_named_pool(named: NamedPool) -> Result(Nil, String) {
  Ok(stop_supervisor(named.supervisor))
}
