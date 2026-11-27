//// Extracts the parameters of a run step.

import bench/workload.{type Parameter, type Step, RunStep}
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import gleam/option.{Some}
import gleam/string.{inspect}

/// Gives the parameters of a `RunStep`. Fails for a reset or a skipped
/// step.
///
/// ```gleam
/// step
/// |> should
/// |> extract_run_parameters
/// |> extract_sources
/// |> be_equal([Reused(1, 0, 0)])
/// |> or_fail_with("Expected the reused id")
/// ```
pub fn extract_run_parameters(
  result: MatchResult(Step),
) -> MatchResult(List(Parameter)) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(step) -> parameters_of(step)
  }
}

fn parameters_of(step: Step) -> MatchResult(List(Parameter)) {
  case step {
    RunStep(parameters:, ..) -> MatchOk(parameters)
    _other ->
      MatchFailed(AssertionFailure(
        operator: "extract_run_parameters",
        message: "",
        payload: Some(CustomMatcherFailure(
          actual: inspect(step),
          description: "Expected a RunStep",
        )),
      ))
  }
}
