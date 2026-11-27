//// Extracts the SQL of each query of a fixture file.

import bench/fixture.{type FixtureFile}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}
import gleam/list.{map}

/// Gives the SQL of each query, in order.
///
/// ```gleam
/// parse_fixture("users.json", text)
/// |> should
/// |> be_ok
/// |> extract_query_sqls
/// |> be_equal(["TRUNCATE TABLE users", "SELECT 1"])
/// |> or_fail_with("Expected the SQL of each query")
/// ```
pub fn extract_query_sqls(
  result: MatchResult(FixtureFile),
) -> MatchResult(List(String)) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(file) -> MatchOk(map(file.queries, fn(query) { query.sql }))
  }
}
