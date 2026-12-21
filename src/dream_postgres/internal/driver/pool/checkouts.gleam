//// A checkout in the manager: it is served, queued, refused, or expired.

import dream_postgres/internal/driver/connection/call.{type Connection}
import dream_postgres/internal/driver/connection/event.{type ConnectError}
import dream_postgres/internal/driver/pool/pool_event.{
  HoldRefused, HoldWaiting, MemberHeld,
}
import dream_postgres/internal/driver/pool/pool_failure.{
  type HoldError, ConnectFailed, HoldDeadlinePassed, NoDatabase, PoolStopped,
}
import dream_postgres/internal/driver/pool/pool_message.{
  type Lease, Lease, WaiterExpired,
}
import dream_postgres/internal/driver/pool/pool_state.{
  type Slot, type State, type Waiter, Draining, Free, HeldBy, Holder, Serving,
  Slot, State, Waiter, tell,
}
import dream_postgres/internal/driver/pool/pool_status.{
  type PoolStatus, PoolStatus,
}
import gleam/dict.{insert, size, to_list, values}
import gleam/erlang/process.{
  type Pid, type Subject, cancel_timer, monitor, self, send, send_after,
}
import gleam/list.{any, append, count, find_map, fold, length, partition}
import gleam/option.{type Option, None, Some}
import gleam/result.{is_ok, map}

/// Each checkout waits in the queue, with a timer for its deadline. The
/// settle after it hands it a free connection at once, if there is one.
pub fn handle_checkout(
  state: State(attachment),
  caller: Pid,
  deadline_milliseconds: Int,
  reply: Subject(Result(Lease, HoldError)),
) -> State(attachment) {
  let id = state.next_id
  let timer =
    send_after(state.subject, deadline_milliseconds, WaiterExpired(id))
  let waiter = Waiter(id:, caller:, reply:, timer:)
  State(..state, waiters: append(state.waiters, [waiter]), next_id: id + 1)
  |> handle_while_draining_refusal
  |> handle_without_database_refusal
  |> handle_checkout_result(id)
}

pub fn expire(state: State(attachment), waiter_id: Int) -> State(attachment) {
  let #(expired, others) = partition(state.waiters, has_waiter_id(_, waiter_id))
  let state = fold(expired, state, handle_waiter_refusal(HoldDeadlinePassed))
  State(..state, waiters: others)
}

pub fn handle_waiters_refusal(
  state: State(attachment),
  error: HoldError,
) -> State(attachment) {
  let state = fold(state.waiters, state, handle_waiter_refusal(error))
  State(..state, waiters: [])
}

/// Hands free connections to the waiters, oldest first. When none is
/// connected and the last connect failed, every waiter gets that error.
pub fn settle(state: State(attachment)) -> State(attachment) {
  let state = serve(state)
  case create_unreachable_error(state) {
    Some(error) -> handle_waiters_refusal(state, ConnectFailed(error))
    None -> state
  }
}

/// The connection of a slot that a checkout can take: connected, and
/// used by no one.
pub fn get_free_connection(slot: Slot) -> Result(Connection(String), Nil) {
  case slot {
    Slot(connection: Some(connection), connected: True, usage: Free, ..) ->
      Ok(connection)
    _ -> Error(Nil)
  }
}

pub fn is_free(slot: Slot) -> Bool {
  get_free_connection(slot) |> is_ok
}

pub fn get_status_of(state: State(attachment)) -> PoolStatus {
  let slots = values(state.slots)
  PoolStatus(
    size: state.settings.size,
    connected: count(slots, is_connected),
    available: count(slots, is_free),
    held: size(state.holders),
    waiting: length(state.waiters),
    last_connect_error: create_unreachable_error(state),
  )
}

/// A pool with no database refuses each hold at once.
fn handle_without_database_refusal(
  state: State(attachment),
) -> State(attachment) {
  case state.settings.has_database {
    True -> state
    False -> handle_waiters_refusal(state, NoDatabase)
  }
}

/// A checkout that no free connection serves at once waits, and the
/// subscriber hears how many wait.
fn handle_checkout_result(
  state: State(attachment),
  waiter_id: Int,
) -> State(attachment) {
  let state = settle(state)
  case any(state.waiters, has_waiter_id(_, waiter_id)) {
    True -> tell(state, HoldWaiting(length(state.waiters)))
    False -> state
  }
}

/// A pool that drains refuses each checkout at once.
fn handle_while_draining_refusal(
  state: State(attachment),
) -> State(attachment) {
  case state.phase {
    Serving -> state
    Draining -> handle_waiters_refusal(state, PoolStopped)
  }
}

fn has_waiter_id(waiter: Waiter, id: Int) -> Bool {
  waiter.id == id
}

/// A step of a fold over waiters: each one gets the error, and the
/// subscriber hears of each refusal.
fn handle_waiter_refusal(
  error: HoldError,
) -> fn(State(attachment), Waiter) -> State(attachment) {
  fn(state, waiter) { handle_refused_waiter(state, waiter, error) }
}

fn serve(state: State(attachment)) -> State(attachment) {
  case state.waiters, find_map(to_list(state.slots), create_free_entry) {
    [oldest, ..others], Ok(#(slot_id, slot, connection)) ->
      State(..state, waiters: others)
      |> run_handoff(oldest, slot_id, slot, connection)
      |> serve
    _, _ -> state
  }
}

fn create_free_entry(
  entry: #(Int, Slot),
) -> Result(#(Int, Slot, Connection(String)), Nil) {
  let #(slot_id, slot) = entry
  get_free_connection(slot) |> map(get_with_place(slot_id, slot, _))
}

fn get_with_place(
  slot_id: Int,
  slot: Slot,
  connection: Connection(String),
) -> #(Int, Slot, Connection(String)) {
  #(slot_id, slot, connection)
}

fn is_connected(slot: Slot) -> Bool {
  slot.connected
}

/// Gives the slot's connection to the waiter. The pool monitors the
/// caller, so the hold ends also when the caller exits.
fn run_handoff(
  state: State(attachment),
  waiter: Waiter,
  slot_id: Int,
  slot: Slot,
  connection: Connection(String),
) -> State(attachment) {
  cancel_timer(waiter.timer)
  let lease_id = state.next_id
  let holder = Holder(slot: slot_id, monitor: monitor(waiter.caller))
  send(waiter.reply, Ok(Lease(lease_id, connection, self())))
  let held = Slot(..slot, usage: HeldBy(lease_id), used_since_check: True)
  let state =
    State(
      ..state,
      slots: insert(state.slots, slot_id, held),
      holders: insert(state.holders, lease_id, holder),
      next_id: lease_id + 1,
    )
  tell(state, MemberHeld(slot_id))
}

/// The last connect error, while no connection is connected.
fn create_unreachable_error(
  state: State(attachment),
) -> Option(ConnectError(String)) {
  case count(values(state.slots), is_connected) {
    0 -> state.last_connect_error
    _connected -> None
  }
}

fn handle_refused_waiter(state: State(attachment), waiter: Waiter, error) {
  cancel_timer(waiter.timer)
  send(waiter.reply, Error(error))
  tell(state, HoldRefused(error))
}
