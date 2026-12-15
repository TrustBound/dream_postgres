//// A row reader for two text columns, the first of which may be NULL.

import dream_postgres/codec.{nullable, text}
import dream_postgres/row.{type Row, column, row}
import gleam/option.{type Option}

/// Reads a nullable text column and a text column.
///
/// ## Example
///
/// ```gleam
/// query("SELECT 'secret', 'kept'")
/// |> all(optional_pair_row.reader(), connection)
/// ```
pub fn reader() -> Row(#(Option(String), String)) {
  use first <- column(nullable(text))
  use second <- column(text)
  row(#(first, second))
}
