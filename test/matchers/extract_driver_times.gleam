//// A matcher that gives the time settings that a client config gives the
//// driver pool.

import dream_postgres/config.{type Config, get_connection_settings}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}

/// Give the time settings of the driver pool for the config, in
/// milliseconds: `#(connect timeout, setup timeout, cancel timeout,
/// health check interval, return rollback timeout)`.
///
/// ## Example
///
/// ```gleam
/// default_config()
/// |> should
/// |> extract_driver_times()
/// |> be_equal(#(5000, 10_000, 2000, 30_000, 5000))
/// |> or_fail_with("Expected the default times")
/// ```
pub fn extract_driver_times(
  result: MatchResult(Config),
) -> MatchResult(#(Int, Int, Int, Int, Int)) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(config) -> driver_times_of(config)
  }
}

fn driver_times_of(config: Config) -> MatchResult(#(Int, Int, Int, Int, Int)) {
  let settings = get_connection_settings(config)
  MatchOk(#(
    settings.connect_timeout_milliseconds,
    settings.setup_timeout_milliseconds,
    settings.cancel_timeout_milliseconds,
    settings.health_check_interval_milliseconds,
    settings.return_rollback_timeout_milliseconds,
  ))
}
