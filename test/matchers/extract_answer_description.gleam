//// Extracts the statement description of an interceptor's answer.

import dream_postgres/interceptor.{
  type Answer, CopyFromAnswer, CopyToAnswer, SqlAnswer, StatementAnswer,
}
import dream_postgres/raw.{type StatementDescription}
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import gleam/option.{Some}
import gleam/string.{inspect}

/// Gives the description of the prepared statement of a statement answer
/// or of a COPY TO answer. The answer of a `run_sql` call and of a COPY
/// FROM, which have no description, fail.
///
/// ```gleam
/// watched
/// |> should
/// |> receive_message(seen, within: 1000)
/// |> be_ok()
/// |> extract_answer_description()
/// |> extract_parameter_type_ids()
/// |> be_equal([23])
/// |> or_fail_with("Expected an int4 parameter")
/// ```
pub fn extract_answer_description(
  result: MatchResult(Answer),
) -> MatchResult(StatementDescription(String)) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(answer) -> description_of(answer)
  }
}

fn description_of(answer: Answer) -> MatchResult(StatementDescription(String)) {
  case answer {
    StatementAnswer(description:, ..) | CopyToAnswer(description:, ..) ->
      MatchOk(description)
    SqlAnswer(..) | CopyFromAnswer(..) ->
      MatchFailed(AssertionFailure(
        operator: "extract_answer_description",
        message: "",
        payload: Some(CustomMatcherFailure(
          actual: inspect(answer),
          description: "expected an answer with a statement description",
        )),
      ))
  }
}
