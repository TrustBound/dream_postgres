//// The loop of the pool manager: one message at a time.

import dream_postgres/internal/driver/pool/check_ins.{
  handle_check_in, handle_down,
}
import dream_postgres/internal/driver/pool/checkouts.{
  expire, get_status_of, handle_checkout,
}
import dream_postgres/internal/driver/pool/closing.{
  drain, exit_received, next, shut_down,
}
import dream_postgres/internal/driver/pool/members.{
  handle_member_report, validate_health,
}
import dream_postgres/internal/driver/pool/pool_message.{
  type PoolMessage, AttachmentRequest, CatalogRequest, CheckIn, CheckOut,
  DrainDeadlinePassed, ExitReceived, HealthCheckDue, MemberReported,
  MonitorFired, StatusRequest, StopRequest, WaiterExpired,
}
import dream_postgres/internal/driver/pool/pool_state.{type State}
import gleam/erlang/process.{type Subject, send}
import gleam/otp/actor.{type Next, continue}

pub fn handle_message(
  state: State(attachment),
  message: PoolMessage(attachment),
) -> Next(State(attachment), PoolMessage(attachment)) {
  case message {
    CheckOut(caller:, deadline_milliseconds:, reply:) ->
      handle_checkout(state, caller, deadline_milliseconds, reply) |> next
    CheckIn(lease_id:) -> handle_check_in(state, lease_id) |> next
    WaiterExpired(waiter_id:) -> expire(state, waiter_id) |> next
    StatusRequest(reply:) -> send_status(reply, state)
    CatalogRequest(reply:) -> send_catalog(reply, state)
    AttachmentRequest(reply:) -> send_attachment(reply, state)
    StopRequest(deadline_milliseconds:, reply:) ->
      drain(state, deadline_milliseconds, [reply]) |> next
    DrainDeadlinePassed -> shut_down(state)
    HealthCheckDue -> validate_health(state) |> next
    MemberReported(report:) -> handle_member_report(state, report) |> next
    MonitorFired(monitor:) -> handle_down(state, monitor) |> next
    ExitReceived(exit:) -> exit_received(state, exit)
  }
}

fn send_status(reply, state: State(attachment)) {
  send(reply, get_status_of(state))
  continue(state)
}

fn send_catalog(reply, state: State(attachment)) {
  send(reply, state.catalog)
  continue(state)
}

fn send_attachment(reply: Subject(attachment), state: State(attachment)) {
  send(reply, state.settings.attachment)
  continue(state)
}
