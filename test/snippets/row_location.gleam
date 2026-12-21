import dream_postgres/tid.{Tid, tid_to_string}

/// Format the second row slot of block fifteen.
pub fn format_row_location() -> String {
  tid_to_string(Tid(block: 15, offset: 2))
}
