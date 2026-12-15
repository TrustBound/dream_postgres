//// The deadline of a request: what happens when it passes, and when its cancel
//// ends.

import dream_postgres/internal/driver/connection/deadline_timer.{stop_timer}
import dream_postgres/internal/driver/connection/refusal.{
  refuse_running, refuse_ticket,
}
import dream_postgres/internal/driver/connection/request_failure.{
  DeadlinePassed, RefusedWithFailure,
}
import dream_postgres/internal/driver/connection/state.{
  type Current, type Running, type State, type Ticket, Current, State,
}
import gleam/list
import gleam/option.{None, Some}

pub fn deadline_passed(state: State(text)) -> Bool {
  state.current |> option.map(current_deadline_passed) |> option.unwrap(False)
}

fn current_deadline_passed(current: Current) -> Bool {
  current.deadline_passed
}

/// After its deadline, a request's caller gets `DeadlinePassed` when its
/// step ends, before the step's own answer, which the caller's alias then
/// drops. A request that the deadline stopped goes no further.
pub fn answer_deadline(
  state: State(text),
  running: Running(text),
) -> State(text) {
  case state.current {
    Some(Current(deadline_passed: True, cancel_confirmed:, ..)) -> {
      refuse_running(running, DeadlinePassed(cancelled: cancel_confirmed))
      state
    }
    _ -> state
  }
}

pub fn end_waiting(state: State(text), id: Int) -> State(text) {
  let #(ended, waiting) = list.partition(state.waiting, has_id(_, id))
  list.each(ended, refuse_ticket(
    _,
    RefusedWithFailure(DeadlinePassed(cancelled: False)),
  ))
  State(..state, waiting:)
}

fn has_id(ticket: Ticket(text), id: Int) -> Bool {
  ticket.id == id
}

pub fn end_current(state: State(text)) -> State(text) {
  option.map(state.current, stop_current_timer)
  State(..state, current: None)
}

fn stop_current_timer(current: Current) -> Nil {
  stop_timer(current.timer)
}
