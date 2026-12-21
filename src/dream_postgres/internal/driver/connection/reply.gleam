//// The reply of a connection process to a caller: the alias that a caller waits
//// on, and the call that waits for it.

import dream_postgres/internal/driver/deadline.{type RequestDeadline}
import gleam/erlang/process.{type Pid}

/// A reply target: an alias of the caller (see the FFI module).
pub type ReplyTo(reply)

pub type CallFailure {
  CallProcessDown
  CallDeadlinePassed
}

/// Sends a request and waits for the answer of the process, for its end,
/// or for the time of `wait`. An `Unbounded` wait has no time.
@external(erlang, "dream_postgres_connection_ffi", "call")
pub fn run_process_call(
  pid: Pid,
  send_request: fn(ReplyTo(reply)) -> Nil,
  wait: RequestDeadline,
) -> Result(reply, CallFailure)

/// Waits for the answer of the process, or for its end, with no timer.
/// Only for a request that the process answers by a deadline of its own.
@external(erlang, "dream_postgres_connection_ffi", "call_until_answer")
pub fn run_process_call_until_answer(
  pid: Pid,
  send_request: fn(ReplyTo(reply)) -> Nil,
) -> Result(reply, CallFailure)

@external(erlang, "dream_postgres_connection_ffi", "reply")
pub fn reply(to: ReplyTo(reply), value: reply) -> Nil
