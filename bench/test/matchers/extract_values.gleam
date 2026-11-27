//// Extracts the value of each parameter.

import bench/workload.{type Parameter, type WorkloadValue}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}
import gleam/list.{map}

/// Gives the value of each parameter, in order.
///
/// ```gleam
/// parameters
/// |> should
/// |> extract_values
/// |> be_equal([BytesValue(inserted_id())])
/// |> or_fail_with("Expected the recorded id")
/// ```
pub fn extract_values(
  result: MatchResult(List(Parameter)),
) -> MatchResult(List(WorkloadValue)) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(parameters) ->
      MatchOk(map(parameters, fn(parameter) { parameter.value }))
  }
}
