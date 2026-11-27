//// Extracts one step of a list of steps.

import bench/workload.{type Step}
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import gleam/list.{drop, first}
import gleam/option.{Some}
import gleam/string.{inspect}

/// Gives the step at `index`, from 0. Fails when there is no such step.
///
/// ```gleam
/// steps
/// |> should
/// |> extract_step_at(1)
/// |> extract_run_parameters
/// |> extract_sources
/// |> be_equal([Generated])
/// |> or_fail_with("Expected a generated value")
/// ```
pub fn extract_step_at(
  result: MatchResult(List(Step)),
  index: Int,
) -> MatchResult(Step) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(steps) -> step_at(steps, index)
  }
}

fn step_at(steps: List(Step), index: Int) -> MatchResult(Step) {
  case steps |> drop(index) |> first {
    Ok(step) -> MatchOk(step)
    Error(Nil) ->
      MatchFailed(AssertionFailure(
        operator: "extract_step_at",
        message: "",
        payload: Some(CustomMatcherFailure(
          actual: inspect(steps),
          description: "Expected a step at index " <> inspect(index),
        )),
      ))
  }
}
