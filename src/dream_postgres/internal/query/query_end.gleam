//// The end of a query: one deadline for all the calls of a query, on the
//// monotonic clock. Each call gets the time that is left, and no call starts
//// after the end. A query with no timeout has no end, and each of its calls
//// waits until the server answers.

import dream_postgres/error.{type Reason, QueryTimeout}
import dream_postgres/internal/driver/deadline.{
  type RequestDeadline, Unbounded, Within,
}
import gleam/result.{map}

/// When a query must end.
pub type QueryEnd {
  /// The query must end by `at_milliseconds`, on the monotonic clock of the
  /// VM.
  EndsAt(at_milliseconds: Int)
  /// The query has no timeout.
  NoEnd
}

/// The end of a query that starts now, with the deadline of the settings.
pub fn get_from_deadline(deadline: RequestDeadline) -> QueryEnd {
  case deadline {
    Within(milliseconds:) ->
      EndsAt(at_milliseconds: monotonic_milliseconds() + milliseconds)
    Unbounded -> NoEnd
  }
}

/// The deadline of the next call of the query: the time that is left until
/// its end, or `Unbounded` for a query with no end. A query whose end has
/// passed starts no call: it is `QueryTimeout`.
pub fn get_next_call_deadline(
  query_end: QueryEnd,
) -> Result(RequestDeadline, Reason) {
  case query_end {
    EndsAt(at_milliseconds:) ->
      get_remaining_milliseconds(at_milliseconds) |> map(Within)
    NoEnd -> Ok(Unbounded)
  }
}

/// The time of the monotonic clock of the VM, in milliseconds.
@external(erlang, "dream_postgres_driver_executor_ffi", "monotonic_milliseconds")
pub fn monotonic_milliseconds() -> Int

// The milliseconds that are left until `at_milliseconds`, or `QueryTimeout`
// when none are.
fn get_remaining_milliseconds(at_milliseconds: Int) -> Result(Int, Reason) {
  let remaining = at_milliseconds - monotonic_milliseconds()
  case remaining > 0 {
    True -> Ok(remaining)
    False -> Error(QueryTimeout(stopped_on_server: True))
  }
}
