//// Extracts the recorded response of one query of a fixture file.

import bench/fixture.{type FixtureFile, type RecordedResponse}
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import gleam/list.{drop, first}
import gleam/option.{Some}
import gleam/string.{inspect}

/// Gives the response of the query at `index`, from 0. Fails when the
/// file has no such query.
///
/// ```gleam
/// parse_fixture("users.json", text)
/// |> should
/// |> be_ok
/// |> extract_response_at(3)
/// |> be_equal(RecordedFailure("QUERY_ERROR", "query_error", "duplicate key"))
/// |> or_fail_with("Expected the recorded failure")
/// ```
pub fn extract_response_at(
  result: MatchResult(FixtureFile),
  index: Int,
) -> MatchResult(RecordedResponse) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(file) -> response_at(file, index)
  }
}

fn response_at(file: FixtureFile, index: Int) -> MatchResult(RecordedResponse) {
  case file.queries |> drop(index) |> first {
    Ok(query) -> MatchOk(query.response)
    Error(Nil) ->
      MatchFailed(AssertionFailure(
        operator: "extract_response_at",
        message: "",
        payload: Some(CustomMatcherFailure(
          actual: inspect(file),
          description: "Expected a query at index " <> inspect(index),
        )),
      ))
  }
}
