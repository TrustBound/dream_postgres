//// A matcher that runs work on the executor of a driver connection of the
//// chosen version, with a deadline for each query.

import dream_postgres/internal/driver/deadline.{type RequestDeadline}
import dream_postgres/internal/query/driver_executor.{executor}
import dream_postgres/internal/query/runner.{type Executor}
import dream_postgres/internal/recorder/secrets.{secrets}
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import fixtures/endpoints.{example_endpoint}
import fixtures/executor_sessions.{type ExecutorSessions, chosen}
import gleam/option.{Some}

/// Run `work` on the executor of the session of the chosen version, with
/// `deadline` for each query: `Within(milliseconds)`, or `Unbounded`. The chain goes on
/// with what `work` gives.
///
/// ## Example
///
/// ```gleam
/// sessions
/// |> should
/// |> run_on_executor_with_deadline(Within(1), fn(executor) {
///   runner.affected(query.query("SELECT pg_sleep(1)"), executor, [])
/// })
/// |> be_error()
/// |> have_cause()
/// |> have_reason()
/// |> be_equal(error.QueryTimeout(stopped_on_server: True))
/// |> or_fail_with("Expected QueryTimeout")
/// ```
pub fn run_on_executor_with_deadline(
  result: MatchResult(ExecutorSessions),
  deadline: RequestDeadline,
  work: fn(Executor) -> a,
) -> MatchResult(a) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(sessions) -> run_on_chosen(sessions, deadline, work)
  }
}

fn run_on_chosen(
  sessions: ExecutorSessions,
  deadline: RequestDeadline,
  work: fn(Executor) -> a,
) -> MatchResult(a) {
  case chosen(sessions) {
    Ok(session) ->
      executor(
        session.catalog,
        example_endpoint(),
        secrets(),
        deadline,
        session.connection,
      )
      |> work
      |> MatchOk
    Error(reason) ->
      MatchFailed(AssertionFailure(
        operator: "run_on_executor",
        message: "",
        payload: Some(CustomMatcherFailure(
          actual: reason,
          description: "expected an executor session of the chosen version",
        )),
      ))
  }
}
