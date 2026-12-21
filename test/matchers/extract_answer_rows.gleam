//// A matcher that gives the cells of the rows of an outcome of an
//// interceptor.

import dream_postgres/interceptor.{
  type Outcome, CopyFromAnswer, CopyToAnswer, SqlAnswer, StatementAnswer,
  copy_rows_to_hidden,
}
import dream_postgres/internal/copy/request.{type CopyRows, on_recorded}
import dream_postgres/raw.{type Cell}
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import gleam/list.{flat_map}
import gleam/option.{Some}
import gleam/string.{inspect}

/// Give the cells of each row of the answer: the rows of a statement, of
/// each statement of a `run_sql` call in order, or of a recorded COPY TO. An
/// error, the count of a COPY FROM and the rows of a database fail.
///
/// ## Example
///
/// ```gleam
/// normalize.apply_normalizer(request, normalize.create_uuid_normalizer(keep: []), fn(_request) { answer })
/// |> should
/// |> extract_answer_rows()
/// |> be_equal([[Binary(placeholder_bytes)]])
/// |> or_fail_with("Expected the placeholder")
/// ```
pub fn extract_answer_rows(
  result: MatchResult(Outcome),
) -> MatchResult(List(List(Cell))) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(outcome) -> rows_of(outcome)
  }
}

fn rows_of(outcome: Outcome) -> MatchResult(List(List(Cell))) {
  case outcome {
    Ok(StatementAnswer(result:, ..)) -> MatchOk(result.rows)
    Ok(SqlAnswer(results:)) ->
      MatchOk(flat_map(results, fn(sql_result) { sql_result.rows }))
    Ok(CopyToAnswer(rows:, ..)) ->
      recorded_rows_of(outcome, copy_rows_to_hidden(rows))
    Ok(CopyFromAnswer(..)) | Error(_) -> no_rows(outcome)
  }
}

fn recorded_rows_of(
  outcome: Outcome,
  rows: CopyRows,
) -> MatchResult(List(List(Cell))) {
  on_recorded(
    rows,
    fn(recorded, _ending) { MatchOk(recorded) },
    no_rows(outcome),
  )
}

fn no_rows(outcome: Outcome) -> MatchResult(List(List(Cell))) {
  MatchFailed(AssertionFailure(
    operator: "extract_answer_rows",
    message: "",
    payload: Some(CustomMatcherFailure(
      actual: inspect(outcome),
      description: "expected an answer with rows",
    )),
  ))
}
