//// The table that `copy.copy_from` stores its rows in, found through the
//// search path or named in a schema.

import dream_postgres/internal/copy/request
import gleam/option.{type Option}

/// The table that `copy.copy_from` stores its rows in.
pub opaque type Table {
  Table(hidden: request.Table)
}

/// A table found through the search path, such as `table("users")`. The
/// name is one identifier: a dot in it is part of the name, not a schema.
pub fn table(name: String) -> Table {
  request.table(name)
  |> Table
}

/// A table in a schema, such as `table_in_schema("billing", "invoices")`.
/// The schema and the name are each quoted on their own.
pub fn table_in_schema(schema: String, name: String) -> Table {
  request.table_in_schema(schema, name)
  |> Table
}

/// The name of the table, without its schema: `"invoices"` for
/// `table_in_schema("billing", "invoices")`.
pub fn get_table_name(table: Table) -> String {
  request.table_name(table.hidden)
}

/// The schema of the table: `Some("billing")` for
/// `table_in_schema("billing", "invoices")`, and `None` for a table found
/// through the search path.
pub fn get_table_schema(table: Table) -> Option(String) {
  request.table_schema(table.hidden)
}

/// The hidden table inside the table, for the modules of this package.
@internal
pub fn table_to_hidden(table: Table) -> request.Table {
  table.hidden
}

/// The table of a hidden table, for the modules of this package.
@internal
pub fn hidden_to_table(hidden: request.Table) -> Table {
  Table(hidden:)
}
