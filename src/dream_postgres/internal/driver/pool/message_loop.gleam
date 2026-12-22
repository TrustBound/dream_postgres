//// The loop of the pool manager: one message at a time.

import dream_postgres/internal/driver/pool/check_ins.{
  handle_check_in, handle_down,
}
import dream_postgres/internal/driver/pool/checkouts.{expire, handle_checkout}
import dream_postgres/internal/driver/pool/closing.{
  drain, exit_received, next, shut_down,
}
import dream_postgres/internal/driver/pool/members.{
  handle_member_report, validate_health,
}
import dream_postgres/internal/driver/pool/pool_failure.{PoolStopped}
import dream_postgres/internal/driver/pool/pool_message.{
  type PoolMessage, AttachmentRequest, CheckIn, CheckOut, DrainDeadlinePassed,
  ExitReceived, HealthCheckDue, MemberReported, MonitorFired, Selection,
  SelectionRequest, StopRequest, WaiterExpired,
}
import dream_postgres/internal/driver/pool/pool_state.{type State}
import gleam/erlang/process.{type Subject, self, send}
import gleam/otp/actor.{type Next, continue}

pub fn handle_message(
  state: State(attachment),
  message: PoolMessage(attachment),
) -> Next(State(attachment), PoolMessage(attachment)) {
  case message {
    CheckOut(selected:, caller:, deadline_milliseconds:, reply:) ->
      check_manager(state, selected, caller, deadline_milliseconds, reply)
    CheckIn(lease_id:) -> handle_check_in(state, lease_id) |> next
    WaiterExpired(waiter_id:) -> expire(state, waiter_id) |> next
    SelectionRequest(reply:) -> send_selection(reply, state)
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

// Never lend a new live session to an operation using the previous
// manager's settings. An offline child still refuses every checkout
// with its specific NoDatabase failure through the normal queue.
fn check_manager(state: State(attachment), selected, caller, deadline, reply) {
  case state.settings.has_database, selected == self() {
    True, False -> refuse_stale(state, reply)
    // A checkout has already settled the queue before reporting its wait.
    // It cannot end a hold, including when a draining pool refuses it.
    _, _ -> handle_checkout(state, caller, deadline, reply) |> continue
  }
}

fn refuse_stale(state, reply) {
  send(reply, Error(PoolStopped))
  continue(state)
}

fn send_selection(reply, state: State(attachment)) {
  send(reply, Selection(self(), state.settings.attachment, state.catalog))
  continue(state)
}

fn send_attachment(reply: Subject(attachment), state: State(attachment)) {
  send(reply, state.settings.attachment)
  continue(state)
}
