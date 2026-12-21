//// The backoff between two tries to connect again: its steps and the jittered
//// wait.

import dream_postgres/reconnect.{type ReconnectStep, ReconnectStep}
import gleam/int.{bitwise_shift_left, clamp, min}

/// How long the process waits before it connects again after a loss. The
/// capped delay is the first delay, twice that after each failed attempt,
/// up to the longest delay. The strategy turns each step into the wait,
/// which the driver keeps between 0 and the longest delay.
pub type Backoff {
  Backoff(
    first_delay_milliseconds: Int,
    longest_delay_milliseconds: Int,
    /// The wait for each step. Full jitter is the default.
    strategy: fn(ReconnectStep) -> Int,
  )
}

/// The wait before a reconnect: the strategy's wait for the step, kept
/// between 0 and the longest delay.
///
/// ## Parameters
///
/// - `backoff`: the backoff settings
/// - `attempt`: the number of failed attempts so far, 0 for the first
/// - `previous_wait_milliseconds`: the wait before the previous attempt,
///   0 for the first
///
/// ## Returns
///
/// The wait in milliseconds.
pub fn create_backoff_wait(
  backoff: Backoff,
  attempt: Int,
  previous_wait_milliseconds: Int,
) -> Int {
  let doubled =
    bitwise_shift_left(backoff.first_delay_milliseconds, min(attempt, 30))
  let capped_delay_milliseconds =
    min(doubled, backoff.longest_delay_milliseconds)
  ReconnectStep(
    attempt:,
    capped_delay_milliseconds:,
    previous_wait_milliseconds:,
  )
  |> backoff.strategy
  |> clamp(min: 0, max: backoff.longest_delay_milliseconds)
}
