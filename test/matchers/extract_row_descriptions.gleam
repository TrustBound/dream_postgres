//// Extracts the columns of each RowDescription message.

import dream_postgres/internal/driver/message.{
  type BackendEvent, type ResultColumn, Reply, RowDescription,
}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}
import gleam/list.{filter_map}

/// Gives the columns of each RowDescription message in the list, in order.
/// Other messages give nothing.
///
/// ```gleam
/// messages
/// |> should
/// |> extract_row_descriptions
/// |> be_equal([expected_columns])
/// |> or_fail_with("Expected one RowDescription")
/// ```
pub fn extract_row_descriptions(
  result: MatchResult(List(BackendEvent(String))),
) -> MatchResult(List(List(ResultColumn(String)))) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(messages) -> MatchOk(filter_map(messages, columns_of))
  }
}

fn columns_of(
  message: BackendEvent(String),
) -> Result(List(ResultColumn(String)), Nil) {
  case message {
    Reply(RowDescription(columns)) -> Ok(columns)
    _other -> Error(Nil)
  }
}
