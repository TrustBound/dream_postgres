//// A matcher that tells if the codec of the chain takes a type of the test
//// catalog (`fixtures/type_catalog`).

import dream_postgres/codec.{type Codec}
import dream_postgres/raw.{type TypeDescription}
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import fixtures/codec_rows.{check_type}
import gleam/option.{Some}
import gleam/string.{inspect}

/// Tell if the codec takes the type `description`. The chain goes on with
/// `True` or `False`.
///
/// ## Example
///
/// ```gleam
/// codec.int
/// |> should
/// |> accept_type(type_catalog.int2())
/// |> be_true()
/// |> or_fail_with("Expected int to take int2")
/// ```
pub fn accept_type(
  result: MatchResult(Codec(a)),
  description: TypeDescription,
) -> MatchResult(Bool) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(codec) -> check_acceptance(check_type(codec, description))
  }
}

fn check_acceptance(answer) {
  case answer {
    Ok(accepted) -> MatchOk(accepted)
    Error(reason) ->
      MatchFailed(AssertionFailure(
        operator: "accept_type",
        message: "",
        payload: Some(CustomMatcherFailure(
          actual: inspect(reason),
          description: "expected a column check",
        )),
      ))
  }
}
