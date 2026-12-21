//// Finds the type description with a name in a list of them.

import dream_postgres/raw.{type TypeDescription}
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import gleam/list.{find}
import gleam/option.{Some}
import gleam/string.{inspect}

/// Gives the first type description whose name is `name`. A list with no
/// such type fails, and shows the list.
///
/// ```gleam
/// types
/// |> should
/// |> find_type_named("int4range")
/// |> extract_type_kind()
/// |> be_equal(Range(element_type_id: 23))
/// |> or_fail_with("Expected a range of int4")
/// ```
pub fn find_type_named(
  result: MatchResult(List(TypeDescription)),
  name: String,
) -> MatchResult(TypeDescription) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(descriptions) -> find_in(descriptions, name)
  }
}

fn find_in(
  descriptions: List(TypeDescription),
  name: String,
) -> MatchResult(TypeDescription) {
  case find(descriptions, fn(description) { description.name == name }) {
    Ok(description) -> MatchOk(description)
    Error(Nil) ->
      MatchFailed(AssertionFailure(
        operator: "find_type_named",
        message: "",
        payload: Some(CustomMatcherFailure(
          actual: inspect(descriptions),
          description: "expected a type named " <> name,
        )),
      ))
  }
}
