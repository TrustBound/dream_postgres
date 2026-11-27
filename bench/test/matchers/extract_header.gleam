//// Extracts the header of a workload.

import bench/workload.{type Header, type Workload}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}

/// Gives the header of the workload.
///
/// ```gleam
/// make_workload(fixtures, shapes, 7, "db")
/// |> should
/// |> extract_header
/// |> be_equal(Header(1, "generated", 7, "db"))
/// |> or_fail_with("Expected the seed in the header")
/// ```
pub fn extract_header(result: MatchResult(Workload)) -> MatchResult(Header) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(workload) -> MatchOk(workload.header)
  }
}
