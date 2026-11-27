//// Proves the pass rule of the soak: within 5% from minute 10 to minute
//// 60, and a slope under 1% for each 10 minutes.

import bench/growth.{
  NoSampleInWindow, Sample, StartValueZero, TooFewMoments, judge_growth,
  least_squares_slope,
}
import dream_test/matchers.{
  be_equal, be_error, be_false, be_ok, be_true, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import matchers/extract_growth_passed.{extract_growth_passed}

/// The tests of the growth rule.
pub fn tests() -> TestSuite {
  describe("the growth rule of the soak", [
    it("passes a flat series", fn() {
      // Arrange
      let samples = [
        Sample(600, 100.0),
        Sample(1800, 100.0),
        Sample(3600, 100.0),
      ]

      // Act
      let verdict = judge_growth(samples, 600, 3600)

      // Assert
      verdict
      |> should
      |> be_ok
      |> extract_growth_passed
      |> be_true
      |> or_fail_with("Expected a flat series to pass")
    }),
    it("fails a series that ends 6% above its start", fn() {
      // Arrange
      let samples = [
        Sample(600, 100.0),
        Sample(1800, 100.0),
        Sample(3000, 100.0),
        Sample(3600, 106.0),
      ]

      // Act
      let verdict = judge_growth(samples, 600, 3600)

      // Assert
      verdict
      |> should
      |> be_ok
      |> extract_growth_passed
      |> be_false
      |> or_fail_with("Expected a change of 6% to fail")
    }),
    it("fails a steady rise of 1% for each 10 minutes", fn() {
      // Arrange
      let samples = [
        Sample(600, 100.0),
        Sample(1200, 101.0),
        Sample(1800, 102.0),
        Sample(2400, 103.0),
        Sample(3000, 104.0),
        Sample(3600, 105.0),
      ]

      // Act
      let verdict = judge_growth(samples, 600, 3600)

      // Assert
      verdict
      |> should
      |> be_ok
      |> extract_growth_passed
      |> be_false
      |> or_fail_with("Expected a slope of 1% for each 10 minutes to fail")
    }),
    it("passes a rise and fall that ends where it started", fn() {
      // Arrange
      let samples = [
        Sample(600, 100.0),
        Sample(1200, 103.0),
        Sample(1800, 104.0),
        Sample(2400, 104.0),
        Sample(3000, 103.0),
        Sample(3600, 100.0),
      ]

      // Act
      let verdict = judge_growth(samples, 600, 3600)

      // Assert
      verdict
      |> should
      |> be_ok
      |> extract_growth_passed
      |> be_true
      |> or_fail_with("Expected a series with no trend to pass")
    }),
    it("ignores the samples before minute 10", fn() {
      // Arrange
      let samples = [
        Sample(10, 20.0),
        Sample(300, 60.0),
        Sample(600, 100.0),
        Sample(3600, 100.0),
      ]

      // Act
      let verdict = judge_growth(samples, 600, 3600)

      // Assert
      verdict
      |> should
      |> be_ok
      |> extract_growth_passed
      |> be_true
      |> or_fail_with("Expected the warm-up growth to be left out")
    }),
    it("gives the least-squares slope of a straight line", fn() {
      // Arrange
      let samples = [Sample(0, 0.0), Sample(10, 10.0), Sample(20, 20.0)]

      // Act
      let slope = least_squares_slope(samples)

      // Assert
      slope
      |> should
      |> be_ok
      |> be_equal(1.0)
      |> or_fail_with("Expected a slope of 1 for each second")
    }),
    it("has no verdict with no sample in the window", fn() {
      // Arrange
      let samples = [Sample(10, 100.0), Sample(20, 100.0)]

      // Act
      let verdict = judge_growth(samples, 600, 3600)

      // Assert
      verdict
      |> should
      |> be_error
      |> be_equal(NoSampleInWindow)
      |> or_fail_with("Expected no sample in the window")
    }),
    it("has no verdict with one moment in the window", fn() {
      // Arrange
      let samples = [Sample(600, 100.0)]

      // Act
      let verdict = judge_growth(samples, 600, 3600)

      // Assert
      verdict
      |> should
      |> be_error
      |> be_equal(TooFewMoments)
      |> or_fail_with("Expected one moment to have no slope")
    }),
    it("has no verdict when the start value is 0", fn() {
      // Arrange
      let samples = [Sample(600, 0.0), Sample(3600, 5.0)]

      // Act
      let verdict = judge_growth(samples, 600, 3600)

      // Assert
      verdict
      |> should
      |> be_error
      |> be_equal(StartValueZero)
      |> or_fail_with("Expected a start of 0 to have no percent")
    }),
  ])
}
