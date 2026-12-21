//// The supervisor calls of the supervision tests.

import fixtures/now_milliseconds.{now_milliseconds}
import gleam/erlang/process.{type Pid, kill, sleep}

/// Wait until the supervisor has restarted the children that ended before
/// this call.
@external(erlang, "dream_postgres_supervision_ffi", "wait_for_restarts")
pub fn wait_for_restarts(supervisor: Pid) -> Nil

/// Stop the supervisor and its children, and wait until it is gone.
@external(erlang, "dream_postgres_supervision_ffi", "stop_supervisor")
pub fn stop_supervisor(supervisor: Pid) -> Nil

/// Restart the only pool under the test supervisor. Wait for a different
/// child before checking that the original named connection works.
pub fn restart_named_pool(supervisor: Pid) -> Result(Nil, String) {
  case get_only_child(supervisor) {
    Ok(pool_pid) -> {
      kill(pool_pid)
      wait_for_new_pool(supervisor, pool_pid, now_milliseconds() + 5000)
    }
    Error(Nil) -> Error("no pool runs under the supervisor")
  }
}

fn wait_for_new_pool(
  supervisor: Pid,
  old_pid: Pid,
  deadline: Int,
) -> Result(Nil, String) {
  let expired = now_milliseconds() > deadline
  handle_pool(supervisor, expired, old_pid, deadline)
}

fn retry_pool(supervisor: Pid, old_pid: Pid, deadline: Int) {
  sleep(10)
  wait_for_new_pool(supervisor, old_pid, deadline)
}

fn handle_pool(supervisor: Pid, expired: Bool, old_pid: Pid, deadline: Int) {
  case get_only_child(supervisor), expired {
    Ok(pool_pid), _ if pool_pid != old_pid -> Ok(Nil)
    _, False -> retry_pool(supervisor, old_pid, deadline)
    _, True -> Error("no new pool ran under the supervisor within 5 seconds")
  }
}

/// Get the running child of a one-child supervisor.
@external(erlang, "dream_postgres_supervision_ffi", "only_child")
fn get_only_child(supervisor: Pid) -> Result(Pid, Nil)
