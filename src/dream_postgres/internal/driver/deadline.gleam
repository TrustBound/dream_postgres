//// A point in time by which a step must end. It reads the monotonic clock
//// of the VM, so a change of the system time does not move it.
////
//// The setup of a connection has one deadline for the TCP connect, TLS and
//// the login together. Each blocking step waits only for the time that is
//// left, so the whole setup ends by the deadline.
////
//// A request has a deadline of its own, which can also be unbounded: a
//// request with no deadline waits until the server answers.

import gleam/int.{max, min}

/// A point in time on the monotonic clock, in milliseconds.
pub opaque type Deadline {
  Deadline(at_milliseconds: Int)
}

/// How long a request may take, from the moment the connection process
/// takes it.
pub type RequestDeadline {
  /// The request ends after `milliseconds`: the driver cancels it on the
  /// server, and its caller gets `DeadlinePassed`.
  Within(milliseconds: Int)
  /// The request has no deadline: no timer runs and no cancel is sent, and
  /// the caller waits until the server answers, or until the connection
  /// ends.
  Unbounded
}

/// The deadline of a request, made longer by `milliseconds`: the time
/// that a caller waits for the answer of a request with this deadline. A
/// request with no deadline stays unbounded.
///
/// ## Parameters
///
/// - `deadline`: the deadline of the request
/// - `milliseconds`: the time to add
///
/// ## Returns
///
/// `Within` the sum, or `Unbounded`.
pub fn extend(
  deadline: RequestDeadline,
  by milliseconds: Int,
) -> RequestDeadline {
  case deadline {
    Within(milliseconds: deadline_milliseconds) ->
      Within(deadline_milliseconds + milliseconds)
    Unbounded -> Unbounded
  }
}

/// A deadline `milliseconds` from now.
///
/// ## Parameters
///
/// - `milliseconds`: how long from now the deadline is
///
/// ## Returns
///
/// The deadline.
pub fn create_deadline(milliseconds: Int) -> Deadline {
  Deadline(at_milliseconds: monotonic_milliseconds() + milliseconds)
}

/// The time that is left until the deadline.
///
/// ## Parameters
///
/// - `deadline`: the deadline
///
/// ## Returns
///
/// The milliseconds until the deadline, or 0 when it has passed.
pub fn get_time_left(deadline: Deadline) -> Int {
  max(deadline.at_milliseconds - monotonic_milliseconds(), 0)
}

/// The time that a step with its own timeout may wait: its timeout, or the
/// time that is left until the deadline when that is shorter.
///
/// ## Parameters
///
/// - `deadline`: the deadline
/// - `timeout_milliseconds`: the step's own timeout
///
/// ## Returns
///
/// The shorter of the two, in milliseconds.
pub fn get_bounded_wait(deadline: Deadline, timeout_milliseconds: Int) -> Int {
  min(timeout_milliseconds, get_time_left(deadline))
}

/// Says whether the deadline has passed.
///
/// ## Parameters
///
/// - `deadline`: the deadline
///
/// ## Returns
///
/// `True` when no time is left.
pub fn has_passed(deadline: Deadline) -> Bool {
  get_time_left(deadline) == 0
}

@external(erlang, "dream_postgres_driver_ffi", "monotonic_milliseconds")
fn monotonic_milliseconds() -> Int
