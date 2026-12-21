//// A matcher that finds the query tree among the notices of the chain.

import dream_postgres/config.{type ServerNotice}
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import gleam/list.{filter_map, last, map}
import gleam/option.{Some}
import gleam/string.{inspect, starts_with}

/// Give the detail of the last notice whose message is PostgreSQL's
/// `rewritten parse tree:`, which holds the query tree. The chain fails
/// when no notice has it.
///
/// ## Example
///
/// ```gleam
/// config
/// |> notices(notices)
/// |> should
/// |> run_on_started_pool(print_the_tree)
/// |> receive_all_messages(notices, within: 500)
/// |> extract_tree_notice_detail()
/// |> contain_string("{QUERY")
/// |> or_fail_with("Expected the query tree")
/// ```
pub fn extract_tree_notice_detail(
  result: MatchResult(List(ServerNotice(String))),
) -> MatchResult(String) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(notices) -> tree_detail(notices)
  }
}

fn tree_detail(notices: List(ServerNotice(String))) -> MatchResult(String) {
  case filter_map(notices, detail_of_tree) |> last {
    Ok(detail) -> MatchOk(detail)
    Error(Nil) ->
      MatchFailed(AssertionFailure(
        operator: "extract_tree_notice_detail",
        message: "",
        payload: Some(CustomMatcherFailure(
          actual: inspect(map(notices, message_of)),
          description: "expected a notice with the query tree",
        )),
      ))
  }
}

fn detail_of_tree(notice: ServerNotice(String)) -> Result(String, Nil) {
  case starts_with(notice.message, "rewritten parse tree"), notice.detail {
    True, Some(detail) -> Ok(detail)
    _, _ -> Error(Nil)
  }
}

fn message_of(notice: ServerNotice(String)) -> String {
  notice.message
}
