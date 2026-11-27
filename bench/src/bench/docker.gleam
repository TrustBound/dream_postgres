//// The docker commands of the soak. Each names only the bench service:
//// its container `dream_postgres_bench_postgres` and its network
//// `dream_postgres_bench`, both named in bench/docker-compose.yml.

import gleam/erlang/process.{sleep}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}

/// The container of the service `bench-postgres`.
pub const container_name = "dream_postgres_bench_postgres"

/// The network of the service `bench-postgres`, which no other service
/// uses.
pub const network_name = "dream_postgres_bench"

/// Why a docker command failed.
pub type CommandError {
  /// The PATH has no `docker`.
  DockerNotFound
  /// docker exited with a status other than 0.
  CommandFailed(arguments: List(String), status: Int, output: BitArray)
}

@external(erlang, "bench_ffi", "run_executable")
fn run_executable(
  name: String,
  arguments: List(String),
) -> Option(#(Int, BitArray))

/// Restarts the bench container.
///
/// ## Returns
///
/// - `Ok(Nil)`: docker restarted it
/// - `Error(CommandError)`: docker is missing or failed
pub fn restart_container() -> Result(Nil, CommandError) {
  docker(["restart", container_name])
}

/// Disconnects the bench container from its network, waits, and connects
/// it again. It connects it again also when the disconnect failed.
///
/// ## Parameters
///
/// - `seconds`: the time without the network
///
/// ## Returns
///
/// - `Ok(Nil)`: both commands worked
/// - `Error(CommandError)`: the first command that failed
pub fn disconnect_network(seconds: Int) -> Result(Nil, CommandError) {
  let disconnected =
    docker(["network", "disconnect", network_name, container_name])
  sleep(seconds * 1000)
  let connected = docker(["network", "connect", network_name, container_name])
  use Nil <- try(disconnected)
  connected
}

fn docker(arguments: List(String)) -> Result(Nil, CommandError) {
  case run_executable("docker", arguments) {
    None -> Error(DockerNotFound)
    Some(#(0, _output)) -> Ok(Nil)
    Some(#(status, output)) -> Error(CommandFailed(arguments, status, output))
  }
}
