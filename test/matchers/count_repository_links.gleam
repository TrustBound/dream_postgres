//// A matcher that counts the repository links (`fixtures/document_links`).

import dream_test/types.{type MatchResult, MatchFailed, MatchOk}
import fixtures/document_links.{type DocumentLinks}
import gleam/list.{length}

/// Count the repository links. The chain goes on with the count.
///
/// ## Example
///
/// ```gleam
/// document_links.read()
/// |> should
/// |> be_ok()
/// |> count_repository_links()
/// |> be_greater_than(0)
/// |> or_fail_with("Expected the documents to have repository links")
/// ```
pub fn count_repository_links(
  result: MatchResult(DocumentLinks),
) -> MatchResult(Int) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(links) -> MatchOk(length(links.repository_links))
  }
}
