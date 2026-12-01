//// A matcher that checks the import lines of the mappings against the
//// imports of a Gleam file, by the names that each module gives.

import dream_postgres/codec.{type CodecMapping}
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import gleam/list
import gleam/option.{Some}
import gleam/string
import simplifile

/// Pass when the imports of the mappings of the chain name the same
/// `module.name` pairs as the imports of the file at `path`. The chain goes
/// on with the pairs.
///
/// ## Example
///
/// ```gleam
/// built_in_codecs()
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
    list.flat_map(mappings, fn(mapping) { mapping.imports })
    |> list.flat_map(import_items)
    |> list.unique
    |> list.sort(string.compare)
  let in_file = case simplifile.read(path) {
    Ok(text) -> file_items(text)
    Error(_) -> []
  }
  case mapped == in_file {
    True -> MatchOk(mapped)
    False ->
      MatchFailed(AssertionFailure(
        operator: "match_imports_of_file",
        message: "",
        payload: Some(CustomMatcherFailure(
          actual: string.inspect(in_file),
          description: "expected the imports " <> string.inspect(mapped),
        )),
      ))
  }
}

// The import lines of a file, each as one line, then their items.
fn file_items(text: String) -> List(String) {
  string.split(text, "\nimport ")
  |> list.drop(1)
  |> list.map(fn(rest) { "import " <> first_import(rest) })
  |> list.map(string.drop_start(_, 7))
  |> list.flat_map(import_items)
  |> list.unique
  |> list.sort(string.compare)
}

fn first_import(rest: String) -> String {
  case string.split_once(rest, "}") {
    Ok(#(head, _)) -> head <> "}"
    Error(Nil) -> rest
  }
}

// `module.{a, type B}` as `module.a` and `module.type B`.
fn import_items(line: String) -> List(String) {
  case string.split_once(line, ".{") {
    Ok(#(module, names)) ->
      string.drop_end(names, 1)
      |> string.split(",")
      |> list.map(string.trim)
      |> list.filter(fn(name) { name != "" })
      |> list.map(fn(name) { module <> "." <> name })
    Error(Nil) -> []
  }
}
