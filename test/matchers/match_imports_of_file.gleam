//// A matcher that checks the import lines of the mappings against the
//// imports of a Gleam file, by the names that each module gives.

import dream_postgres/codec.{type CodecMapping}
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import gleam/list.{drop, filter, flat_map, map, sort, unique}
import gleam/option.{Some}
import gleam/string.{drop_end, drop_start, inspect, split, split_once, trim}
import simplifile.{read}

/// Pass when the imports of the mappings of the chain name the same
/// `module.name` pairs as the imports of the file at `path`. The chain goes
/// on with the pairs.
///
/// ## Example
///
/// ```gleam
/// standard_codecs()
/// |> should
/// |> match_imports_of_file("test/snippets/codec_mapping_imports.gleam")
/// |> or_fail_with("Expected the imports of the snippet")
/// ```
pub fn match_imports_of_file(
  result: MatchResult(List(CodecMapping)),
  path: String,
) -> MatchResult(List(String)) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(mappings) -> compare(mappings, path)
  }
}

fn compare(
  mappings: List(CodecMapping),
  path: String,
) -> MatchResult(List(String)) {
  let mapped =
    flat_map(mappings, fn(mapping) { mapping.imports })
    |> flat_map(import_items)
    |> unique
    |> sort(string.compare)
  case read(path) {
    Ok(text) -> compare_imports(mapped, file_items(text))
    Error(reason) ->
      MatchFailed(AssertionFailure(
        operator: "match_imports_of_file",
        message: "Could not read " <> path,
        payload: Some(CustomMatcherFailure(
          actual: inspect(reason),
          description: "expected a readable Gleam file",
        )),
      ))
  }
}

// The import lines of a file, each as one line, then their items.
fn file_items(text: String) -> List(String) {
  split(text, "\nimport ")
  |> drop(1)
  |> map(fn(rest) { "import " <> first_import(rest) })
  |> map(drop_start(_, 7))
  |> flat_map(import_items)
  |> unique
  |> sort(string.compare)
}

fn first_import(rest: String) -> String {
  case split_once(rest, "}") {
    Ok(#(head, _)) -> head <> "}"
    Error(Nil) -> rest
  }
}

// `module.{a, type B}` as `module.a` and `module.type B`.
fn import_items(line: String) -> List(String) {
  case split_once(line, ".{") {
    Ok(#(module, names)) ->
      drop_end(names, 1)
      |> split(",")
      |> map(trim)
      |> filter(fn(name) { name != "" })
      |> map(fn(name) { module <> "." <> name })
    Error(Nil) -> []
  }
}

fn compare_imports(mapped: List(String), in_file: List(String)) {
  case mapped == in_file {
    True -> MatchOk(mapped)
    False ->
      MatchFailed(AssertionFailure(
        operator: "match_imports_of_file",
        message: "",
        payload: Some(CustomMatcherFailure(
          actual: inspect(in_file),
          description: "expected the imports " <> inspect(mapped),
        )),
      ))
  }
}
