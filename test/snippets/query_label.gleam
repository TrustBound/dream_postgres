import dream_postgres/query.{type Query, get_statement_name}
import gleam/option.{None, Some}

/// The name of a query for a metric, or "unnamed" for a query with no name.
pub fn format_query_label(query: Query) -> String {
  case get_statement_name(query) {
    Some(name) -> name
    None -> "unnamed"
  }
}
