//// Extracts the value source of each parameter.

import bench/workload.{type Parameter, type ValueSource}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}
import gleam/list.{map}

/// Gives the source of each parameter, in order.
///
/// ```gleam
/// parameters
/// |> should
/// |> extract_sources
/// |> be_equal([Generated, Reused(1, 0, 0)])
/// |> or_fail_with("Expected a generated and a reused value")
/// ```
pub fn extract_sources(
  result: MatchResult(List(Parameter)),
) -> MatchResult(List(ValueSource)) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(parameters) ->
      MatchOk(map(parameters, fn(parameter) { parameter.source }))
  }
}
