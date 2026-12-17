import dream_postgres/query.{type Query, get_statement_sql}

/// A log line with the SQL of a query. It holds no parameter value.
pub fn format_sql_line(query: Query) -> String {
  "sql: " <> get_statement_sql(query)
}
