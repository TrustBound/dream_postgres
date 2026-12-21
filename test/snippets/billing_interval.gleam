import dream_postgres/time.{Interval, interval_to_string}

/// Format calendar months separately from days and seconds.
pub fn format_billing_interval() -> String {
  interval_to_string(Interval(months: 14, days: 3, microseconds: 3_723_000_004))
}
