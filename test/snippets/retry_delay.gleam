import dream_postgres/reconnect.{ReconnectStep, get_jitter_delay}

/// Draw a wait bounded by the current retry cap.
pub fn get_retry_delay(cap: Int) -> Int {
  get_jitter_delay(ReconnectStep(
    attempt: 0,
    capped_delay_milliseconds: cap,
    previous_wait_milliseconds: 0,
  ))
}
