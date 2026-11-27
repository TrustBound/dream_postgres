//// Extracts the steps of the first session of a workload.

import bench/workload.{type Step, type Workload}
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import gleam/option.{Some}
import gleam/string.{inspect}

/// Gives the steps of the first session. Fails for a workload with no
/// session.
///
/// ```gleam
/// make_workload([fixture], statement_shapes(), 7, "db")
/// |> should
/// |> extract_first_session_steps
/// |> extract_step_at(0)
/// |> be_equal(ResetStep("TRUNCATE TABLE users"))
/// |> or_fail_with("Expected the reset first")
/// ```
pub fn extract_first_session_steps(
  result: MatchResult(Workload),
) -> MatchResult(List(Step)) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(workload) -> first_session_steps(workload)
  }
}

fn first_session_steps(workload: Workload) -> MatchResult(List(Step)) {
  case workload.sessions {
    [session, ..] -> MatchOk(session.steps)
    [] ->
      MatchFailed(AssertionFailure(
        operator: "extract_first_session_steps",
        message: "",
        payload: Some(CustomMatcherFailure(
          actual: inspect(workload),
          description: "Expected a workload with a session",
        )),
      ))
  }
}
