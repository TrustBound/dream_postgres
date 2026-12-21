//// Extracts the type descriptions of an interceptor's answer.

import dream_postgres/interceptor.{
  type Answer, CopyFromAnswer, CopyToAnswer, SqlAnswer, StatementAnswer,
}
import dream_postgres/raw.{type TypeDescription}
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import gleam/option.{Some}
import gleam/string.{inspect}

/// Gives the types of the columns and parameters of a statement answer or
/// of a COPY TO answer, with the types of their parts. The answer of a
/// `run_sql` call and of a COPY FROM, which have no types, fail.
///
/// ```gleam
/// watched
/// |> should
/// |> receive_message(seen, within: 1000)
/// |> be_ok()
/// |> extract_answer_types()
/// |> find_type_named("int4range")
/// |> extract_type_kind()
/// |> be_equal(Range(element_type_id: 23))
/// |> or_fail_with("Expected a range of int4")
/// ```
pub fn extract_answer_types(
  result: MatchResult(Answer),
) -> MatchResult(List(TypeDescription)) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(answer) -> types_of(answer)
  }
}

fn types_of(answer: Answer) -> MatchResult(List(TypeDescription)) {
  case answer {
    StatementAnswer(types:, ..) | CopyToAnswer(types:, ..) -> MatchOk(types)
    SqlAnswer(..) | CopyFromAnswer(..) ->
      MatchFailed(AssertionFailure(
        operator: "extract_answer_types",
        message: "",
        payload: Some(CustomMatcherFailure(
          actual: inspect(answer),
          description: "expected an answer with type descriptions",
        )),
      ))
  }
}
