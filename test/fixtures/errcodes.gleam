//// The named codes of the errcodes.txt file of each supported PostgreSQL
//// version, from the copies under test/fixtures/errcodes.

import gleam/list.{filter, filter_map}
import gleam/result.{unwrap}
import gleam/string.{split}
import simplifile.{read}

/// Each code of the errcodes.txt file of PostgreSQL `version` that has a
/// condition name, as `#(code, condition_name)`. A line of the file is
/// code, severity, macro and name; a line with no name is a second macro
/// for a named code, and is not in the list.
///
/// ## Example
///
/// ```gleam
/// errcodes.named_codes("16")
/// // -> [#("00000", "successful_completion"), ..]
/// ```
pub fn named_codes(version: String) -> List(#(String, String)) {
  let path = "test/fixtures/errcodes/postgresql-" <> version <> ".txt"
  let text = read(path) |> unwrap("")
  split(text, "\n")
  |> filter_map(named_code)
}

fn named_code(line: String) -> Result(#(String, String), Nil) {
  case split(line, " ") |> filter(fn(part) { part != "" }) {
    [code, _severity, "ERRCODE_" <> _, name] -> Ok(#(code, name))
    _ -> Error(Nil)
  }
}
