//// The pass rule of the soak: a value that does not grow.
////
//// The value at the end of the window must be within 5% of the value at
//// its start, and the least-squares slope over the window must be under
//// 1% of the start value for each 10 minutes.

import gleam/float.{absolute_value}
import gleam/int.{to_float}
import gleam/list.{filter, first, fold, last, length}
import gleam/result.{replace_error, try}

/// The largest change from the start to the end of the window, in percent.
pub const largest_change_percent = 5.0

/// The largest slope, in percent of the start value for each 10 minutes.
pub const largest_slope_percent = 1.0

/// One sample of a value.
pub type Sample {
  Sample(seconds: Int, value: Float)
}

/// The verdict on one series of samples.
pub type GrowthVerdict {
  GrowthVerdict(
    start_value: Float,
    end_value: Float,
    /// The change from the start to the end, in percent of the start, as
    /// an absolute value.
    change_percent: Float,
    /// The least-squares slope, in percent of the start value for each 10
    /// minutes. Below 0 when the value shrinks.
    slope_percent_per_ten_minutes: Float,
    passed: Bool,
  )
}

/// Why the rule could not be checked.
pub type GrowthError {
  /// No sample is in the window.
  NoSampleInWindow
  /// The window has samples at fewer than two moments, so it has no slope.
  TooFewMoments
  /// The start value is 0, so no change is a percent of it.
  StartValueZero
}

/// Checks the rule over a window of the samples.
///
/// ## Parameters
///
/// - `samples`: the samples, in the order they were taken
/// - `start_seconds`: the start of the window, for example 600 for
///   minute 10. The start value is the first sample at or after it.
/// - `end_seconds`: the end of the window, for example 3600 for minute 60.
///   The end value is the last sample at or before it.
///
/// ## Returns
///
/// - `Ok(GrowthVerdict)`: the values, the slope and whether they pass
/// - `Error(GrowthError)`: the window has too few samples, or its start
///   value is 0
pub fn judge_growth(
  samples: List(Sample),
  start_seconds: Int,
  end_seconds: Int,
) -> Result(GrowthVerdict, GrowthError) {
  let window =
    filter(samples, fn(sample) {
      sample.seconds >= start_seconds && sample.seconds <= end_seconds
    })
  use start <- try(first(window) |> replace_error(NoSampleInWindow))
  use end <- try(last(window) |> replace_error(NoSampleInWindow))
  use Nil <- try(check_start_value(start.value))
  use slope_per_second <- try(least_squares_slope(window))
  let change_percent =
    absolute_value(end.value -. start.value) /. start.value *. 100.0
  let slope_percent = slope_per_second *. 600.0 /. start.value *. 100.0
  Ok(GrowthVerdict(
    start_value: start.value,
    end_value: end.value,
    change_percent:,
    slope_percent_per_ten_minutes: slope_percent,
    passed: change_percent <=. largest_change_percent
      && slope_percent <. largest_slope_percent,
  ))
}

fn check_start_value(value: Float) -> Result(Nil, GrowthError) {
  case value == 0.0 {
    True -> Error(StartValueZero)
    False -> Ok(Nil)
  }
}

/// The least-squares slope of the samples, in value units each second.
///
/// ## Parameters
///
/// - `samples`: the samples
///
/// ## Returns
///
/// - `Ok(Float)`: the slope
/// - `Error(TooFewMoments)`: all samples have the same time, or there are
///   none
pub fn least_squares_slope(
  samples: List(Sample),
) -> Result(Float, GrowthError) {
  let count = to_float(length(samples))
  let #(sum_x, sum_y, sum_xx, sum_xy) =
    fold(samples, #(0.0, 0.0, 0.0, 0.0), fn(sums, sample) {
      let #(sum_x, sum_y, sum_xx, sum_xy) = sums
      let x = to_float(sample.seconds)
      #(
        sum_x +. x,
        sum_y +. sample.value,
        sum_xx +. x *. x,
        sum_xy +. x *. sample.value,
      )
    })
  let denominator = count *. sum_xx -. sum_x *. sum_x
  case denominator == 0.0 {
    True -> Error(TooFewMoments)
    False -> Ok({ count *. sum_xy -. sum_x *. sum_y } /. denominator)
  }
}
