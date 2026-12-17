import dream_postgres/query.{type Query, get_statement_parameters}
import gleam/list.{length}

/// The number of parameters of a query.
pub fn get_parameter_count(query: Query) -> Int {
  length(get_statement_parameters(query))
}
