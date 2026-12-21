//// The members of the pool: what they report, and the health check of their
//// connections.

import dream_postgres/internal/driver/connection/call.{type Connection}
import dream_postgres/internal/driver/pool/checkouts.{
  get_free_connection, is_free,
}
import dream_postgres/internal/driver/pool/pool_event.{
  type PoolEvent, MemberConnectFailed, MemberConnected, MemberDisconnected,
  MemberFree, MemberReconnected, MemberReplacing,
}
import dream_postgres/internal/driver/pool/pool_message.{HealthCheckDue}
import dream_postgres/internal/driver/pool/pool_state.{
  type Slot, type State, type Usage, Free, Maintained, MemberProcess, Slot,
  State, tell,
}
import dream_postgres/internal/driver/pool_member.{
  type Member, type MemberReport, MemberReady, MemberStarted, SessionBack,
  SessionLost, get_pid,
}
import gleam/dict.{type Dict, get, insert, map_values}
import gleam/erlang/process.{send_after}
import gleam/option.{type Option, None, Some}
import gleam/result

/// Changes the state for the report, then tells the subscriber the event
/// of the report, and `MemberFree` when the report freed the member's
/// connection.
pub fn handle_member_report(
  state: State(attachment),
  report: MemberReport,
) -> State(attachment) {
  let slot_id = handle_slot_report(report)
  let changed = create_state_after_report(state, report)
  let told =
    create_event_of_report(report)
    |> option.map(tell(changed, _))
    |> option.unwrap(changed)
  case is_slot_free(state, slot_id), is_slot_free(told, slot_id) {
    False, True -> tell(told, MemberFree(slot_id))
    True, True | True, False | False, False -> told
  }
}

/// Changes the slot of a member that runs. A member's reports all come
/// before the monitor of its exit, so the slot is there.
pub fn set_slot(
  state: State(attachment),
  slot_id: Int,
  change: fn(Slot) -> Slot,
) -> State(attachment) {
  get(state.slots, slot_id)
  |> result.map(change)
  |> result.map(insert(state.slots, slot_id, _))
  |> result.map(get_with_slots(state, _))
  |> result.unwrap(state)
}

/// Gives each connection that was free and unused for a whole interval to
/// its member for a health check, and sets the timer for the next one. A
/// connection that was used in the interval proved itself: it waits for
/// the next interval.
pub fn validate_health(state: State(attachment)) -> State(attachment) {
  send_after(
    state.subject,
    state.settings.health_check_interval_milliseconds,
    HealthCheckDue,
  )
  State(..state, slots: map_values(state.slots, handle_health_result))
}

fn is_slot_free(state: State(attachment), slot_id: Int) -> Bool {
  get(state.slots, slot_id) |> result.map(is_free) |> result.unwrap(False)
}

fn handle_slot_report(report: MemberReport) -> Int {
  report.slot
}

fn create_event_of_report(report: MemberReport) -> Option(PoolEvent) {
  case report {
    pool_member.MemberConnected(slot:, ..) -> Some(MemberConnected(slot))
    SessionLost(slot:, error:) -> Some(MemberDisconnected(slot, error))
    SessionBack(slot:) -> Some(MemberReconnected(slot))
    pool_member.MemberConnectFailed(slot:, error:) ->
      Some(MemberConnectFailed(slot, error))
    pool_member.MemberReplacing(slot:) -> Some(MemberReplacing(slot))
    MemberStarted(..) | MemberReady(..) -> None
  }
}

fn create_state_after_report(
  state: State(attachment),
  report: MemberReport,
) -> State(attachment) {
  case report {
    MemberStarted(slot:, member:) -> handle_member_start(state, slot, member)
    pool_member.MemberConnected(slot:, connection:) ->
      State(..state, last_connect_error: None)
      |> set_slot(slot, connected(_, connection))
    MemberReady(slot:) -> set_slot(state, slot, get_with_usage(_, Free))
    SessionLost(slot:, ..) ->
      set_slot(state, slot, get_with_connected(_, False))
    SessionBack(slot:) ->
      State(..state, last_connect_error: None)
      |> set_slot(slot, get_with_connected(_, True))
    pool_member.MemberConnectFailed(error:, ..) ->
      State(..state, last_connect_error: Some(error))
    pool_member.MemberReplacing(slot:) -> set_slot(state, slot, omit_connection)
  }
}

fn handle_member_start(
  state: State(attachment),
  slot_id: Int,
  member: Member,
) -> State(attachment) {
  let monitor = process.monitor(get_pid(member))
  let slot =
    Slot(
      process: MemberProcess(member:, monitor:),
      connection: None,
      connected: False,
      usage: Free,
      used_since_check: False,
    )
  State(..state, slots: insert(state.slots, slot_id, slot))
}

fn connected(slot: Slot, connection: Connection(String)) -> Slot {
  Slot(
    ..slot,
    connection: Some(connection),
    connected: True,
    usage: Free,
    used_since_check: True,
  )
}

fn get_with_usage(slot: Slot, usage: Usage) -> Slot {
  Slot(..slot, usage:)
}

fn get_with_connected(slot: Slot, connected: Bool) -> Slot {
  Slot(..slot, connected:)
}

fn omit_connection(slot: Slot) -> Slot {
  Slot(..slot, connection: None, connected: False)
}

fn get_with_slots(
  state: State(attachment),
  slots: Dict(Int, Slot),
) -> State(attachment) {
  State(..state, slots:)
}

fn handle_health_result(_slot_id: Int, slot: Slot) -> Slot {
  case get_free_connection(slot), slot.used_since_check {
    Ok(connection), False -> {
      pool_member.validate_health(slot.process.member, connection)
      Slot(..slot, usage: Maintained)
    }
    _busy_or_used, _ -> Slot(..slot, used_since_check: False)
  }
}
