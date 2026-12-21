//// A matcher that finds the relative links whose document or heading is
//// not there (`fixtures/document_links`).

import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import fixtures/document_links.{
  type DocumentLinks, type RelativeLink, heading_anchor,
}
import gleam/list.{contains, filter, filter_map, map, reverse, try_map}
import gleam/option.{None, Some}
import gleam/string.{concat, inspect, split, starts_with}
import simplifile.{read}

/// Find the relative links whose target document cannot be read, or whose
/// anchor is not the anchor of a heading of that document. The chain goes
/// on with those links.
///
/// ## Example
///
/// ```gleam
/// document_links.read()
/// |> should
/// |> be_ok()
/// |> relative_links_to_missing_targets()
/// |> be_equal([])
/// |> or_fail_with("Expected every relative link to reach its heading")
/// ```
pub fn relative_links_to_missing_targets(
  result: MatchResult(DocumentLinks),
) -> MatchResult(List(RelativeLink)) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(links) -> validate_targets(links.relative_links)
  }
}

fn validate_targets(
  links: List(RelativeLink),
) -> MatchResult(List(RelativeLink)) {
  case try_map(links, validate_target) {
    Ok(checked) -> MatchOk(filter_map(checked, get_broken_link))
    Error(failure) -> MatchFailed(failure)
  }
}

fn get_broken_link(checked) {
  case checked {
    None -> Error(Nil)
    Some(link) -> Ok(link)
  }
}

fn validate_target(link: RelativeLink) {
  let path = target_path(link)
  case read(from: path) {
    Ok(content) -> Ok(get_missing_anchor(content, link))
    Error(reason) ->
      Error(AssertionFailure(
        operator: "relative_links_to_missing_targets",
        message: "Could not open " <> path,
        payload: Some(CustomMatcherFailure(
          actual: inspect(reason),
          description: "expected a readable document linked by " <> link.file,
        )),
      ))
  }
}

fn target_path(link: RelativeLink) -> String {
  case link.target {
    "" -> link.file
    target -> folder_of(link.file) <> target
  }
}

fn folder_of(file: String) -> String {
  case split(file, "/") |> reverse {
    [_document, ..folders] ->
      reverse(folders)
      |> map(fn(folder) { folder <> "/" })
      |> concat
    [] -> ""
  }
}

fn anchors_of(content: String) -> List(String) {
  content
  |> split("\n")
  |> filter(starts_with(_, "#"))
  |> map(heading_anchor)
}

fn get_missing_anchor(content: String, link: RelativeLink) {
  use anchor <- option.then(link.anchor)
  case contains(anchors_of(content), anchor) {
    True -> None
    False -> Some(link)
  }
}
