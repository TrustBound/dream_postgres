import dream_postgres/range.{Exclusive, Inclusive, Range, range_to_string}
import gleam/int.{to_string}

/// Format a half-open week.
pub fn format_week() -> String {
  range_to_string(Range(Inclusive(1), Exclusive(8)), to_string)
}
