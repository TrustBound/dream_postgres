//// Backoff strategies with no randomness, so a test knows each wait.

import dream_postgres/reconnect.{type ReconnectStep}

/// Waits exactly the capped delay: the first delay, doubled for each
/// failed attempt, up to the longest.
pub fn capped_delay(step: ReconnectStep) -> Int {
  step.capped_delay_milliseconds
}
