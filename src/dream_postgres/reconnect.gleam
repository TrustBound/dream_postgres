//// One wait before a connection tries to connect again, and the default
//// strategy that picks it.

import dream_postgres/internal/driver/connection/backoff.{BackoffStep} as connection_backoff

/// One wait before a connection tries to connect again.
pub type ReconnectStep {
  /// Supplies the retry count and previous wait to a reconnect strategy.
  ReconnectStep(
    /// The number of failed attempts so far: 0 for the first wait.
    attempt: Int,
    /// The first delay, doubled for each failed attempt, up to the longest
    /// delay.
    capped_delay_milliseconds: Int,
    /// The wait before the previous attempt: 0 for the first wait.
    previous_wait_milliseconds: Int,
  )
}

/// The default reconnect strategy, "full jitter": a random wait from 0 to
/// the capped delay of the step. Connections that lost the server at the
/// same moment then come back at different moments.
///
/// ### Draw a wait bounded by the current retry cap <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/retry_delay.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/reconnect.{ReconnectStep, get_jitter_delay}
///
/// /// Draw a wait bounded by the current retry cap.
/// pub fn get_retry_delay(cap: Int) -> Int {
///   get_jitter_delay(ReconnectStep(
///     attempt: 0,
///     capped_delay_milliseconds: cap,
///     previous_wait_milliseconds: 0,
///   ))
/// }
/// ```
pub fn get_jitter_delay(step: ReconnectStep) -> Int {
  connection_backoff.get_jitter_delay(BackoffStep(
    attempt: step.attempt,
    capped_delay_milliseconds: step.capped_delay_milliseconds,
    previous_wait_milliseconds: step.previous_wait_milliseconds,
  ))
}
