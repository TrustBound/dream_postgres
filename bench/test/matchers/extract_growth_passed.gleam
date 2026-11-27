//// Extracts whether a growth verdict passed.

import bench/growth.{type GrowthVerdict}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}

/// Gives the `passed` field of the verdict.
///
/// ```gleam
/// judge_growth(samples, 600, 3600)
/// |> should
/// |> be_ok
/// |> extract_growth_passed
/// |> be_true
/// |> or_fail_with("Expected a flat series to pass")
/// ```
pub fn extract_growth_passed(
  result: MatchResult(GrowthVerdict),
) -> MatchResult(Bool) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(verdict) -> MatchOk(verdict.passed)
  }
}
