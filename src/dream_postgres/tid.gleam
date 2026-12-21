//// The Gleam value of PostgreSQL's `tid`: where a row version is stored.

import gleam/int.{to_string}

/// A row version's place: its block number (0 to 4294967295) and its
/// position in the block (0 to 65535).
pub type Tid {
  /// Identifies a physical row version by block number and offset within that block.
  Tid(block: Int, offset: Int)
}

/// The text of a row version's place, as PostgreSQL writes it: `(0,1)`.
///
/// ### Format the second row slot of block fifteen <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/row_location.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/tid.{Tid, tid_to_string}
///
/// /// Format the second row slot of block fifteen.
/// pub fn format_row_location() -> String {
///   tid_to_string(Tid(block: 15, offset: 2))
/// }
/// ```
pub fn tid_to_string(tid: Tid) -> String {
  "(" <> to_string(tid.block) <> "," <> to_string(tid.offset) <> ")"
}
