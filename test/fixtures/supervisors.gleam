//// The supervisor calls of the supervision tests.

import fixtures/now_milliseconds.{now_milliseconds}
import gleam/erlang/process.{type Name, type Pid, kill, named, sleep}

/// Wait until the supervisor has restarted the children that ended before
/// this call.
@external(erlang, "dream_postgres_supervision_ffi", "wait_for_restarts")
pub fn wait_for_restarts(supervisor: Pid) -> Nil

/// Stop the supervisor and its children, and wait until it is gone.
@external(erlang, "dream_postgres_supervision_ffi", "stop_supervisor")
pub fn stop_supervisor(supervisor: Pid) -> Nil

/// Kills the pool under the name, so its supervisor starts it again, and
/// waits up to 5 seconds until a new pool runs under the name.
///
/// ## Example
///
/// ```gleam
/// supervisors.restart_named_pool(pool_name)
/// ```
pub fn restart_named_pool(pool_name: Name(message)) -> Result(Nil, String) {
  case named(pool_name) {
    Ok(pool_pid) -> {
      kill(pool_pid)
      wait_for_new_pool(pool_name, pool_pid, now_milliseconds() + 5000)
    }
    Error(Nil) -> Error("no pool runs under the name")
  }
}

fn wait_for_new_pool(
  pool_name: Name(message),
  old_pid: Pid,
  deadline: Int,
) -> Result(Nil, String) {
  let expired = now_milliseconds() > deadline
  handle_pool(pool_name, expired, old_pid, deadline)
}

fn retry_pool(pool_name: Name(message), old_pid: Pid, deadline: Int) {
  sleep(10)
  wait_for_new_pool(pool_name, old_pid, deadline)
}

fn handle_pool(
  pool_name: Name(message),
  expired: Bool,
  old_pid: Pid,
  deadline: Int,
) {
  case named(pool_name), expired {
    Ok(pool_pid), _ if pool_pid != old_pid -> Ok(Nil)
    _, False -> retry_pool(pool_name, old_pid, deadline)
    _, True -> Error("no new pool ran under the name within 5 seconds")
  }
}
