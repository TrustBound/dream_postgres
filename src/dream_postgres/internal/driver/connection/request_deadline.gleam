//// The deadline of a request: what happens when it passes, and when its cancel
//// ends.

import dream_postgres/internal/driver/connection/deadline_timer.{stop_timer}
import dream_postgres/internal/driver/connection/refusal.{
  handle_running_refusal, handle_ticket_refusal,
}
import dream_postgres/internal/driver/connection/request_failure.{
  DeadlinePassed, RefusedWithFailure,
}
import dream_postgres/internal/driver/connection/state.{
  type Current, type Running, type State, type Ticket, Current, State,
}
import gleam/list.{each, partition}
import gleam/option.{None, Some, map, unwrap}

pub fn has_deadline_passed(state: State(text)) -> Bool {
  state.current |> map(has_current_deadline_passed) |> unwrap(False)
}

/// After its deadline, a request's caller gets `DeadlinePassed` when its
/// step ends, before the step's own answer, which the caller's alias then
/// drops. A request that the deadline stopped goes no further.
pub fn handle_deadline(
  state: State(text),
  running: Running(text),
) -> State(text) {
  case state.current {
    Some(Current(deadline_passed: True, cancel_confirmed:, ..)) -> {
      handle_running_refusal(
        running,
        DeadlinePassed(cancelled: cancel_confirmed),
      )
      state
    }
    _ -> state
  }
}

pub fn stop_waiting(state: State(text), id: Int) -> State(text) {
  let #(ended, waiting) = partition(state.waiting, has_id(_, id))
  each(ended, handle_ticket_refusal(
    _,
    RefusedWithFailure(DeadlinePassed(cancelled: False)),
  ))
  State(..state, waiting:)
}

pub fn stop_current(state: State(text)) -> State(text) {
  map(state.current, stop_current_timer)
  State(..state, current: None)
}

fn has_current_deadline_passed(current: Current) -> Bool {
  current.deadline_passed
}

fn has_id(ticket: Ticket(text), id: Int) -> Bool {
  ticket.id == id
}

fn stop_current_timer(current: Current) -> Nil {
  stop_timer(current.timer)
}
