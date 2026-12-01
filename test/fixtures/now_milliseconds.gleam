//// The clock of the waiting helpers in the tests.

/// The monotonic time in milliseconds. A helper that waits adds its
/// limit to this once, then compares each look with that deadline, so the
/// wait is bounded by time and not by the speed of the machine.
///
/// ## Example
///
/// ```gleam
/// let deadline = now_milliseconds() + 5000
/// ```
@external(erlang, "dream_postgres_test_ffi", "monotonic_milliseconds")
pub fn now_milliseconds() -> Int
