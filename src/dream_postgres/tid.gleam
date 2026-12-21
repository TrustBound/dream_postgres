//// The Gleam value of PostgreSQL's `tid`: where a row version is stored.

import gleam/int.{to_string}

/// A row version's place: its block number (0 to 4294967295) and its
/// position in the block (0 to 65535).
pub type Tid {
  Tid(block: Int, offset: Int)
}

/// The text of a row version's place, as PostgreSQL writes it: `(0,1)`.
pub fn tid_to_string(tid: Tid) -> String {
  "(" <> to_string(tid.block) <> "," <> to_string(tid.offset) <> ")"
}
