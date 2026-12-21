//// Extracts the command result of an interceptor's statement answer.

import dream_postgres/interceptor.{
  type Answer, CopyFromAnswer, CopyToAnswer, SqlAnswer, StatementAnswer,
}
import dream_postgres/raw.{type CommandResult}
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import gleam/option.{Some}
import gleam/string.{inspect}

/// Gives the rows, the command tag and the row count of a statement
/// answer. Every other answer fails.
///
/// ```gleam
/// watched
/// |> should
/// |> receive_message(seen, within: 1000)
/// |> be_ok()
/// |> extract_answer_result()
/// |> be_equal(CommandResult(rows: [[Null]], tag: "SELECT 1", count: 1))
/// |> or_fail_with("Expected one row with a NULL")
/// ```
pub fn extract_answer_result(
  result: MatchResult(Answer),
) -> MatchResult(CommandResult) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(answer) -> result_of(answer)
  }
}

fn result_of(answer: Answer) -> MatchResult(CommandResult) {
  case answer {
    StatementAnswer(result: command_result, ..) -> MatchOk(command_result)
    SqlAnswer(..) | CopyFromAnswer(..) | CopyToAnswer(..) ->
      MatchFailed(AssertionFailure(
        operator: "extract_answer_result",
        message: "",
        payload: Some(CustomMatcherFailure(
          actual: inspect(answer),
          description: "expected the answer of a statement",
        )),
      ))
  }
}
