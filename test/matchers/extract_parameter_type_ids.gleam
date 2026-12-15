//// Extracts the type OID of each parameter of a statement description.

import dream_postgres/raw.{type ParameterDescription, type StatementDescription}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}
import gleam/list

/// Gives the type OID of each parameter of the statement, in order.
///
/// ```gleam
/// description
/// |> should
/// |> extract_parameter_type_ids()
/// |> be_equal([23])
/// |> or_fail_with("Expected an int4 parameter")
/// ```
pub fn extract_parameter_type_ids(
  result: MatchResult(StatementDescription(String)),
) -> MatchResult(List(Int)) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(description) ->
      MatchOk(list.map(description.parameters, type_id_of))
  }
}

fn type_id_of(parameter: ParameterDescription) -> Int {
  parameter.type_id
}
