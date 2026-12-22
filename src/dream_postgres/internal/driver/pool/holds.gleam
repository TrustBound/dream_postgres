//// A hold from the caller's side: the check out, the check in, and the reads
//// that need no connection.

import dream_postgres/internal/driver/connection/call.{type Connection}
import dream_postgres/internal/driver/pool/pool_failure.{
  type HoldError, type PoolNotRunning, PoolNotRunning, PoolStopped,
}
import dream_postgres/internal/driver/pool/pool_message.{
  type Lease, type Pool, type PoolMessage, type Selection, AttachmentRequest,
  CheckIn, CheckOut, SelectionRequest, deliver,
}
import gleam/erlang/process.{
  type Down, type Pid, type Subject, demonitor_process, new_selector,
  new_subject, select_map, select_specific_monitor, selector_receive_forever,
  self, subject_owner,
}
import gleam/result.{flatten, map, map_error, replace_error, try}

/// Holds one connection for the callback, which may send it any number of
/// commands, for example the commands of a transaction. The hold ends when
/// the callback returns or raises, or the caller's process exits. A transaction
/// that the callback leaves open is rolled back before the pool hands the
/// connection out again.
///
/// ## Parameters
///
/// - `pool`: the pool
/// - `selected`: the manager that supplied the checkout settings
/// - `deadline_milliseconds`: the longest time to wait in the queue for a
///   free connection
/// - `callback`: what to do with the connection
///
/// ## Returns
///
/// - `Ok(value)`: the value of the callback
/// - `Error(HoldDeadlinePassed)`: no connection was free before the deadline
/// - `Error(ConnectFailed(error))`: no connection is connected, and the
///   last connect failed with `error`
/// - `Error(PoolStopped)`: the pool stops, or it is gone
/// - `Error(NoDatabase)`: the pool has no database
pub fn hold(
  pool: Pool(attachment),
  selected: Pid,
  deadline_milliseconds: Int,
  callback: fn(Connection(String)) -> value,
) -> Result(value, HoldError) {
  use lease <- map(run_check_out(pool, selected, deadline_milliseconds))
  run_with_check_in(lease, run_check_in, callback, lease.connection)
}

/// Read the settings and catalog in a single request and retain their
/// owner. A checkout cannot combine them with a different live session.
pub fn get_selection(
  pool: Pool(attachment),
) -> Result(Selection(attachment), PoolNotRunning) {
  ask(pool, SelectionRequest)
}

/// The value that the pool's user attached to the pool in its settings.
/// It is read from the pool process, so a handle of a name gives the value
/// of the pool that runs under the name now: after a restart by a
/// supervisor, the one of the child spec again.
///
/// ## Parameters
///
/// - `pool`: the pool, or a handle of its name
///
/// ## Returns
///
/// - `Ok(attachment)`: the value of the pool's settings
/// - `Error(PoolNotRunning)`: the pool is gone, or no pool runs under the
///   name now
pub fn attachment(
  pool: Pool(attachment),
) -> Result(attachment, PoolNotRunning) {
  ask(pool, AttachmentRequest)
}

/// Sends a request to the manager and waits for its answer. The manager
/// answers each request; a manager that is gone, or a name that no
/// manager has, gives `PoolStopped`. The request goes to the process ID
/// that the subject has now, never to the name, so a manager that exits
/// at that moment gives `PoolStopped` too, not a crash of the caller.
pub fn ask(
  pool: Pool(attachment),
  make: fn(Subject(reply)) -> PoolMessage(attachment),
) -> Result(reply, PoolNotRunning) {
  use manager <- try(get_manager_pid(pool))
  let reply_to = new_subject()
  let monitor = process.monitor(manager)
  deliver(manager, make(reply_to))
  let answer =
    new_selector()
    |> select_map(reply_to, Ok)
    |> select_specific_monitor(monitor, handle_pool_down)
    |> selector_receive_forever
  demonitor_process(monitor)
  answer
}

// A caller can catch an exception without exiting. Only the runtime can
// guarantee cleanup on that path while preserving the original exception.
@external(erlang, "dream_postgres_pool_ffi", "run_with_check_in")
fn run_with_check_in(
  lease: Lease,
  check_in: fn(Lease) -> Nil,
  callback: fn(Connection(String)) -> value,
  connection: Connection(String),
) -> value

/// Ends the hold at the manager that gave the lease. When that manager is
/// gone, the message is dropped, and there is nothing to end.
fn run_check_in(lease: Lease) -> Nil {
  deliver(lease.manager, CheckIn(lease.id))
}

fn run_check_out(
  pool: Pool(attachment),
  selected: Pid,
  deadline_milliseconds: Int,
) -> Result(Lease, HoldError) {
  ask(pool, CheckOut(selected, self(), deadline_milliseconds, _))
  |> map_error(get_stopped_hold)
  |> flatten
}

/// A pool that does not run refuses a hold with `PoolStopped`.
fn get_stopped_hold(_not_running: PoolNotRunning) -> HoldError {
  PoolStopped
}

/// The manager process of the pool, or of its name now.
fn get_manager_pid(pool: Pool(attachment)) -> Result(Pid, PoolNotRunning) {
  subject_owner(pool.subject) |> replace_error(PoolNotRunning)
}

fn handle_pool_down(_down: Down) -> Result(reply, PoolNotRunning) {
  Error(PoolNotRunning)
}
