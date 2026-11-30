//// The timer of a request's deadline: it starts when the connection process
//// takes the request, and it stops when the request ends. A request with no
//// deadline has no timer.

import dream_postgres/internal/driver/connection/process_message.{
  type Message, DeadlineReached,
}
import dream_postgres/internal/driver/deadline.{
  type RequestDeadline, Unbounded, Within,
}
import gleam/erlang/process.{type Subject, type Timer}
import gleam/option.{type Option, None, Some}

/// Starts the timer that tells the process when the deadline of the
/// request `id` passes.
pub fn start_timer(
  subject: Subject(Message(text)),
  deadline: RequestDeadline,
  id: Int,
) -> Option(Timer) {
  case deadline {
    Within(milliseconds:) ->
      Some(process.send_after(subject, milliseconds, DeadlineReached(id)))
    Unbounded -> None
  }
}

/// Stops the timer of a request, when it has one.
pub fn stop_timer(timer: Option(Timer)) -> Nil {
  option.map(timer, process.cancel_timer)
  Nil
}
