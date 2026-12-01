//// A matcher that gives the statement description of a `server_text`
//// description.

import dream_postgres/raw.{type StatementDescription}
import dream_postgres/server_text.{type Described}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}

/// Give the statement description, without the notices.
///
/// ## Example
///
/// ```gleam
/// config
/// |> should
/// |> describe_with_server_text(<<"SELECT 1 AS one":utf8>>)
/// |> be_ok()
/// |> extract_described()
/// |> extract_description_columns()
/// |> extract_column_names()
/// |> be_equal([<<"one":utf8>>])
/// |> or_fail_with("Expected the column one")
/// ```
pub fn extract_described(
  result: MatchResult(Described),
) -> MatchResult(StatementDescription(BitArray)) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(described) -> MatchOk(described.description)
  }
}
