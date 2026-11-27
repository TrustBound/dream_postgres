//// What a caller counts while it replays: each measured step, whether it
//// matched the recording, its latency, and each failure by its label.

import bench/histogram.{type Histogram, merge, new as new_histogram, record}
import gleam/dict.{type Dict, fold, get, insert, new as empty_dictionary}
import gleam/result.{unwrap}

/// The counts of one caller, or of several callers merged.
pub type Statistics {
  Statistics(
    /// The steps that started and ended in the measured window.
    steps: Int,
    /// The measured steps whose result matched the recording: the same
    /// row count, or a failure where the recording failed.
    matched: Int,
    /// The measured steps whose result did not match the recording.
    mismatched: Int,
    /// The measured steps that failed, by the label of the failure.
    step_failures: Dict(String, Int),
    /// The sessions, or the transaction commands of a session, that
    /// failed, by the label of the failure. These are counted in the
    /// whole run, also outside the measured window.
    session_failures: Dict(String, Int),
    latency_microseconds: Histogram,
  )
}

/// No count yet.
///
/// ## Returns
///
/// Statistics with every count at 0.
pub fn new_statistics() -> Statistics {
  Statistics(
    steps: 0,
    matched: 0,
    mismatched: 0,
    step_failures: empty_dictionary(),
    session_failures: empty_dictionary(),
    latency_microseconds: new_histogram(),
  )
}

/// Counts one measured step.
///
/// ## Parameters
///
/// - `statistics`: the counts
/// - `latency_microseconds`: the time of the step
/// - `matched`: whether its result matched the recording
/// - `failure_label`: the label of its failure, or `Error(Nil)` when it
///   worked
///
/// ## Returns
///
/// The counts with the step.
pub fn record_step(
  statistics: Statistics,
  latency_microseconds: Int,
  matched: Bool,
  failure_label: Result(String, Nil),
) -> Statistics {
  let #(matched_count, mismatched_count) = case matched {
    True -> #(statistics.matched + 1, statistics.mismatched)
    False -> #(statistics.matched, statistics.mismatched + 1)
  }
  Statistics(
    ..statistics,
    steps: statistics.steps + 1,
    matched: matched_count,
    mismatched: mismatched_count,
    step_failures: count_failure(statistics.step_failures, failure_label),
    latency_microseconds: record(
      statistics.latency_microseconds,
      latency_microseconds,
    ),
  )
}

fn count_failure(
  failures: Dict(String, Int),
  failure_label: Result(String, Nil),
) -> Dict(String, Int) {
  case failure_label {
    Ok(label) -> add_count(failures, label, 1)
    Error(Nil) -> failures
  }
}

fn add_count(
  counts: Dict(String, Int),
  label: String,
  count: Int,
) -> Dict(String, Int) {
  insert(counts, label, { get(counts, label) |> unwrap(0) } + count)
}

/// Counts one failure of a session or of a transaction command.
///
/// ## Parameters
///
/// - `statistics`: the counts
/// - `label`: the label of the failure
///
/// ## Returns
///
/// The counts with the failure.
pub fn record_session_failure(
  statistics: Statistics,
  label: String,
) -> Statistics {
  Statistics(
    ..statistics,
    session_failures: add_count(statistics.session_failures, label, 1),
  )
}

/// Adds the counts of two callers.
///
/// ## Parameters
///
/// - `first`: the counts of one caller
/// - `second`: the counts of another
///
/// ## Returns
///
/// The sum.
pub fn merge_statistics(first: Statistics, second: Statistics) -> Statistics {
  Statistics(
    steps: first.steps + second.steps,
    matched: first.matched + second.matched,
    mismatched: first.mismatched + second.mismatched,
    step_failures: merge_counts(first.step_failures, second.step_failures),
    session_failures: merge_counts(
      first.session_failures,
      second.session_failures,
    ),
    latency_microseconds: merge(
      first.latency_microseconds,
      second.latency_microseconds,
    ),
  )
}

fn merge_counts(
  first: Dict(String, Int),
  second: Dict(String, Int),
) -> Dict(String, Int) {
  fold(second, first, add_count)
}
