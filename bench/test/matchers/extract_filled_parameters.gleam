//// Extracts the parameters that `fill_parameters` filled.

import bench/random.{type Random}
import bench/workload.{type Parameter}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}

/// Gives the parameters, without the next state of the generator.
///
/// ```gleam
/// fill_parameters([UuidType], candidates, new(1))
/// |> should
/// |> extract_filled_parameters
/// |> extract_sources
/// |> be_equal([Reused(1, 0, 0)])
/// |> or_fail_with("Expected the newest id")
/// ```
pub fn extract_filled_parameters(
  result: MatchResult(#(List(Parameter), Random)),
) -> MatchResult(List(Parameter)) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(#(parameters, _random)) -> MatchOk(parameters)
  }
}
