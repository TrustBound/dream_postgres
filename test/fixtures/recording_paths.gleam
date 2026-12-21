//// Paths of recording files for the tests, each one used by one recorder
//// only.

import gleam/bit_array.{base16_encode}
import gleam/erlang/reference.{new}
import gleam/string.{inspect}

/// A path in `directory` that no other call gives: `<name>_<unique>.json`.
///
/// ## Example
///
/// ```gleam
/// recording_paths.unique(in: "build/no_database_recordings", name: "empty")
/// // -> "build/no_database_recordings/empty_2F2F65...json"
/// ```
pub fn unique(in directory: String, name name: String) -> String {
  let unique_text = base16_encode(<<inspect(new()):utf8>>)
  directory <> "/" <> name <> "_" <> unique_text <> ".json"
}
