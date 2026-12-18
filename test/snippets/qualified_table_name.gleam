import dream_postgres/table.{type Table, get_table_name, get_table_schema}
import gleam/option.{None, Some}

/// The name of a table with its schema, when it has one.
pub fn format_qualified_name(table: Table) -> String {
  case get_table_schema(table) {
    Some(schema) -> schema <> "." <> get_table_name(table)
    None -> get_table_name(table)
  }
}
