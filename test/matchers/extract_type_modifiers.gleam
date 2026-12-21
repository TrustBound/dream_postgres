//// Extracts the type modifier of each column description.

import dream_postgres/raw.{type ColumnDescription}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}
import gleam/list.{map}

/// Gives the type modifier of each column, in order: -1 for a column
/// with none.
///
/// ```gleam
/// columns
/// |> should
/// |> extract_type_modifiers()
/// |> be_equal([24])
/// |> or_fail_with("Expected the modifier of a varchar(20)")
/// ```
pub fn extract_type_modifiers(
  result: MatchResult(List(ColumnDescription(String))),
) -> MatchResult(List(Int)) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(columns) -> MatchOk(map(columns, type_modifier_of))
  }
}

fn type_modifier_of(column: ColumnDescription(String)) -> Int {
  column.type_modifier
}
