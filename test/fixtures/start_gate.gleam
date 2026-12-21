//// Stop only the first worker of an isolated public startup call.
//// Normal connection and authentication tests run separately.

import dream_errors.{get_cause}
import dream_postgres/config.{set_setup_timeout}
import dream_postgres/listener.{start_listener, stop_listener}
import driver/fake_server.{free_port}
import driver/reconnect_server.{monitor_count}
import fixtures/protocol_peer.{config_failure, observe_connection}
import fixtures/server_pools.{config}
import gleam/erlang/process.{self}
import gleam/result.{flatten, try}

type Action {
  Stall
  StallSession
  StopSession
  Abnormal
  Terminate
}

/// Hold the client worker until the public startup deadline passes.
pub fn read_start_timeout() {
  let settings = config(free_port()) |> set_setup_timeout(150)
  during_start(Stall, fn() { observe_connection(settings, "") }) |> flatten
}

/// End a newly spawned session before its first network operation.
pub fn read_start_loss() {
  let settings = config(free_port()) |> set_setup_timeout(500)
  during_start(Terminate, fn() { observe_connection(settings, "") }) |> flatten
}

/// Hold the listener worker before authentication.
pub fn read_listener_timeout() {
  let settings = config(free_port()) |> set_setup_timeout(150)
  during_start(Stall, fn() { check_listener(settings) }) |> flatten
}

/// Delay the linked session while the starter is descheduled.
pub fn read_listener_init_failure() {
  let settings = config(free_port()) |> set_setup_timeout(150)
  during_start(StallSession, fn() { check_listener(settings) }) |> flatten
}

/// Count monitors in the isolated caller after its worker has exited.
pub fn read_exit_monitors() {
  let settings = config(free_port()) |> set_setup_timeout(500)
  during_start(Terminate, fn() {
    use reason <- try(observe_connection(settings, ""))
    use count <- try(monitor_count(self()))
    Ok(#(reason, count))
  })
  |> flatten
}

/// Delay the newly created manager until the real pool deadline.
pub fn read_pool_timeout() {
  check_pool(Stall)
}

/// End the first linked child of a starting pool.
pub fn read_pool_failure() {
  check_pool(StopSession)
}

/// Terminate a manager before it accepts any requests.
pub fn read_pool_exit() {
  check_pool(Terminate)
}

/// Signal the test manager with a binary exit reason.
pub fn read_abnormal_exit() {
  check_pool(Abnormal)
}

fn check_pool(action) {
  let settings = config(free_port())
  during_start(action, fn() { config_failure(settings) }) |> flatten
}

fn check_listener(settings) {
  case start_listener(settings) {
    Error(problem) -> Ok(get_cause(problem).reason)
    Ok(listener) -> {
      stop_listener(listener)
      Error("Unexpected listener on an unused port")
    }
  }
}

@external(erlang, "start_gate_ffi", "during_start")
fn during_start(action: Action, run: fn() -> a) -> Result(a, String)
