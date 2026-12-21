//// The loop of the pool manager: one message at a time.

import dream_postgres/internal/driver/pool/check_ins.{after_down, check_in}
import dream_postgres/internal/driver/pool/checkouts.{
  check_out_request, expire, status_of,
}
import dream_postgres/internal/driver/pool/closing.{
  drain, exit_received, next, shut_down,
}
import dream_postgres/internal/driver/pool/members.{after_report, check_health}
import dream_postgres/internal/driver/pool/pool_message.{
  type PoolMessage, AttachmentRequest, CatalogRequest, CheckIn, CheckOut,
  DrainDeadlinePassed, ExitReceived, HealthCheckDue, MemberReported,
  MonitorFired, StatusRequest, StopRequest, WaiterExpired,
}
import dream_postgres/internal/driver/pool/pool_state.{type State}
import gleam/erlang/process.{send}
import gleam/otp/actor.{type Next, continue}

pub fn handle_message(
  state: State(attachment),
  message: PoolMessage(attachment),
) -> Next(State(attachment), PoolMessage(attachment)) {
  case message {
    CheckOut(caller:, deadline_milliseconds:, reply:) ->
      check_out_request(state, caller, deadline_milliseconds, reply) |> next
    CheckIn(lease_id:) -> check_in(state, lease_id) |> next
    WaiterExpired(waiter_id:) -> expire(state, waiter_id) |> next
    StatusRequest(reply:) -> {
      send(reply, status_of(state))
      continue(state)
    }
    CatalogRequest(reply:) -> {
      send(reply, state.catalog)
      continue(state)
    }
    AttachmentRequest(reply:) -> {
      send(reply, state.settings.attachment)
      continue(state)
    }
    StopRequest(deadline_milliseconds:, reply:) ->
      drain(state, deadline_milliseconds, [reply]) |> next
    DrainDeadlinePassed -> shut_down(state)
    HealthCheckDue -> check_health(state) |> next
    MemberReported(report:) -> after_report(state, report) |> next
    MonitorFired(monitor:) -> after_down(state, monitor) |> next
    ExitReceived(exit:) -> exit_received(state, exit)
  }
}
