//// A latency histogram with log-linear buckets, in whole units (the
//// caller picks the unit, for example microseconds).
////
//// A value below 16 has a bucket of its own. Above it, each power of two
//// has 16 buckets of the same width, so a bucket is at most 1/16 (6.25%)
//// wider than its lower bound. A percentile is the upper bound of the
//// bucket that holds its rank, so it is never below the true value and at
//// most 6.25% above it.

import gleam/dict.{type Dict, fold, get, insert, keys, new as empty_dictionary}
import gleam/float.{ceiling, round}
import gleam/int.{
  bitwise_shift_left, bitwise_shift_right, compare, max, to_float,
}
import gleam/list.{map, sort}
import gleam/result.{unwrap}

const sub_buckets = 16

/// The counts of the values in each bucket.
pub opaque type Histogram {
  Histogram(counts: Dict(Int, Int), total: Int)
}

/// Why a percentile has no value.
pub type PercentileError {
  /// The histogram has no value.
  HistogramEmpty
  /// The fraction is not above 0 and at most 1.
  FractionOutOfRange(fraction: Float)
}

/// An empty histogram.
///
/// ## Returns
///
/// The histogram with no value.
pub fn new() -> Histogram {
  Histogram(empty_dictionary(), 0)
}

/// Adds one value.
///
/// ## Parameters
///
/// - `histogram`: the histogram
/// - `value`: the value. A value below 0 counts as 0.
///
/// ## Returns
///
/// The histogram with the value.
pub fn record(histogram: Histogram, value: Int) -> Histogram {
  let index = bucket_index(max(value, 0))
  let count = get(histogram.counts, index) |> unwrap(0)
  Histogram(insert(histogram.counts, index, count + 1), histogram.total + 1)
}

/// Adds the values of two histograms.
///
/// ## Parameters
///
/// - `first`: a histogram
/// - `second`: another histogram
///
/// ## Returns
///
/// One histogram with the values of both.
pub fn merge(first: Histogram, second: Histogram) -> Histogram {
  let counts =
    fold(second.counts, first.counts, fn(counts, index, count) {
      insert(counts, index, { get(counts, index) |> unwrap(0) } + count)
    })
  Histogram(counts, first.total + second.total)
}

/// The number of values.
///
/// ## Parameters
///
/// - `histogram`: the histogram
///
/// ## Returns
///
/// The count of the values.
pub fn total(histogram: Histogram) -> Int {
  histogram.total
}

/// The bucket of a value.
///
/// ## Parameters
///
/// - `value`: a value of 0 or more
///
/// ## Returns
///
/// The index of its bucket: the value itself below 16.
pub fn bucket_index(value: Int) -> Int {
  case value < sub_buckets {
    True -> value
    False -> {
      let shift = highest_bit(value, 0) - 4
      let top = bitwise_shift_right(value, shift)
      sub_buckets + shift * sub_buckets + { top - sub_buckets }
    }
  }
}

/// The highest value that a bucket holds.
///
/// ## Parameters
///
/// - `index`: the index of the bucket
///
/// ## Returns
///
/// The upper bound of the bucket.
pub fn bucket_upper_bound(index: Int) -> Int {
  case index < sub_buckets {
    True -> index
    False -> {
      let shift = { index - sub_buckets } / sub_buckets
      let top = sub_buckets + { index - sub_buckets } % sub_buckets
      bitwise_shift_left(top + 1, shift) - 1
    }
  }
}

/// The position of the highest set bit: 0 for 1, 4 for 16 to 31.
fn highest_bit(value: Int, position: Int) -> Int {
  case value > 1 {
    True -> highest_bit(bitwise_shift_right(value, 1), position + 1)
    False -> position
  }
}

/// A percentile, as the upper bound of the bucket that holds its rank.
/// The rank of a fraction is `ceiling(fraction * total)`, from 1.
///
/// ## Parameters
///
/// - `histogram`: the histogram
/// - `fraction`: the percentile as a fraction, for example 0.99 for p99
///
/// ## Returns
///
/// - `Ok(Int)`: the upper bound of the bucket of the rank
/// - `Error(PercentileError)`: the histogram is empty, or the fraction is
///   not above 0 and at most 1
pub fn percentile(
  histogram: Histogram,
  fraction: Float,
) -> Result(Int, PercentileError) {
  case histogram.total, fraction >. 0.0 && fraction <=. 1.0 {
    0, _in_range -> Error(HistogramEmpty)
    _total, False -> Error(FractionOutOfRange(fraction))
    total, True -> {
      let rank = max(1, round(ceiling(fraction *. to_float(total))))
      Ok(bucket_at_rank(histogram, rank))
    }
  }
}

fn bucket_at_rank(histogram: Histogram, rank: Int) -> Int {
  histogram.counts
  |> keys
  |> sort(compare)
  |> find_rank(histogram.counts, rank, 0)
}

fn find_rank(
  indexes: List(Int),
  counts: Dict(Int, Int),
  rank: Int,
  seen: Int,
) -> Int {
  case indexes {
    [] -> 0
    [index, ..rest] ->
      rank_in_bucket(
        index,
        rest,
        counts,
        rank,
        seen + { get(counts, index) |> unwrap(0) },
      )
  }
}

fn rank_in_bucket(
  index: Int,
  rest: List(Int),
  counts: Dict(Int, Int),
  rank: Int,
  seen: Int,
) -> Int {
  case seen >= rank {
    True -> bucket_upper_bound(index)
    False -> find_rank(rest, counts, rank, seen)
  }
}

/// The buckets that hold values, in order, as pairs of the upper bound
/// and the count, for the results file.
///
/// ## Parameters
///
/// - `histogram`: the histogram
///
/// ## Returns
///
/// The pairs, from the lowest bucket.
pub fn buckets(histogram: Histogram) -> List(#(Int, Int)) {
  histogram.counts
  |> keys
  |> sort(compare)
  |> map(fn(index) {
    #(bucket_upper_bound(index), get(histogram.counts, index) |> unwrap(0))
  })
}
