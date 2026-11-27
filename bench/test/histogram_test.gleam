//// Proves the buckets and the percentile maths of the histogram.

import bench/histogram.{
  FractionOutOfRange, HistogramEmpty, bucket_index, bucket_upper_bound, merge,
  new, percentile, record, total,
}
import dream_test/matchers.{be_equal, be_error, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/int.{range}

/// The tests of the histogram.
pub fn tests() -> TestSuite {
  describe("the latency histogram", [
    it("gives a value below 16 a bucket of its own", fn() {
      // Arrange
      let value = 7

      // Act
      let upper_bound = bucket_upper_bound(bucket_index(value))

      // Assert
      upper_bound
      |> should
      |> be_equal(7)
      |> or_fail_with("Expected 7 to be its own bucket")
    }),
    it("puts 50 in the bucket of 50 and 51", fn() {
      // Arrange
      let value = 50

      // Act
      let upper_bound = bucket_upper_bound(bucket_index(value))

      // Assert
      upper_bound
      |> should
      |> be_equal(51)
      |> or_fail_with("Expected the bucket of 50 to end at 51")
    }),
    it("gives p50 of 1 to 100 as the upper bound of the bucket of 50", fn() {
      // Arrange
      let latency = range(from: 1, to: 101, with: new(), run: record)

      // Act
      let p50 = percentile(latency, 0.5)

      // Assert
      p50
      |> should
      |> be_ok
      |> be_equal(51)
      |> or_fail_with("Expected p50 of 1 to 100 to be 51")
    }),
    it("gives p99 of 1 to 100 as the upper bound of the bucket of 99", fn() {
      // Arrange
      let latency = range(from: 1, to: 101, with: new(), run: record)

      // Act
      let p99 = percentile(latency, 0.99)

      // Assert
      p99
      |> should
      |> be_ok
      |> be_equal(99)
      |> or_fail_with("Expected p99 of 1 to 100 to be 99")
    }),
    it("gives p95 of 1 to 100 as the upper bound of the bucket of 95", fn() {
      // Arrange
      let latency = range(from: 1, to: 101, with: new(), run: record)

      // Act
      let p95 = percentile(latency, 0.95)

      // Assert
      p95
      |> should
      |> be_ok
      |> be_equal(95)
      |> or_fail_with("Expected p95 of 1 to 100 to be 95")
    }),
    it("gives the rank of the largest value for a fraction of 1", fn() {
      // Arrange
      let latency = range(from: 1, to: 101, with: new(), run: record)

      // Act
      let maximum = percentile(latency, 1.0)

      // Assert
      maximum
      |> should
      |> be_ok
      |> be_equal(103)
      |> or_fail_with("Expected the bucket of 100, which ends at 103")
    }),
    it("has no percentile when it is empty", fn() {
      // Arrange
      let latency = new()

      // Act
      let p50 = percentile(latency, 0.5)

      // Assert
      p50
      |> should
      |> be_error
      |> be_equal(HistogramEmpty)
      |> or_fail_with("Expected an empty histogram to have no p50")
    }),
    it("refuses a fraction of 0", fn() {
      // Arrange
      let latency = record(new(), 10)

      // Act
      let p0 = percentile(latency, 0.0)

      // Assert
      p0
      |> should
      |> be_error
      |> be_equal(FractionOutOfRange(0.0))
      |> or_fail_with("Expected a fraction of 0 to be refused")
    }),
    it("adds the counts of two histograms", fn() {
      // Arrange
      let first = record(record(new(), 3), 900)
      let second = record(record(record(new(), 3), 70), 70_000)

      // Act
      let merged = merge(first, second)

      // Assert
      total(merged)
      |> should
      |> be_equal(5)
      |> or_fail_with("Expected 2 and 3 values to make 5")
    }),
  ])
}
