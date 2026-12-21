//// The table that `copy.copy_from` stores its rows in, found through the
//// search path or named in a schema.

import dream_postgres/internal/copy/request.{get_name_from_table, get_schema}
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
pub fn create_table_in_schema(schema: String, name: String) -> Table {
  request.create_table_in_schema(schema, name)
  |> Table
}

/// Gets the name of a table, without its schema.
///
/// Returns `"invoices"` for `table_in_schema("billing", "invoices")`.
///
/// ### Name the audit table of a table <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/audit_table_name.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/table.{type Table, get_table_name}
///
/// /// The name of the audit table of a table.
/// pub fn format_audit_table(table: Table) -> String {
///   "audit_" <> get_table_name(table)
/// }
/// ```
pub fn get_table_name(table: Table) -> String {
  get_name_from_table(table.hidden)
}

/// Gets the schema of a table.
///
/// Returns `Some("billing")` for `table_in_schema("billing", "invoices")`,
/// and `None` for a table found through the search path.
///
/// ### Write the full name of a table <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/qualified_table_name.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/table.{type Table, get_table_name, get_table_schema}
/// import gleam/option.{None, Some}
///
/// /// The name of a table with its schema, when it has one.
/// pub fn format_qualified_name(table: Table) -> String {
///   case get_table_schema(table) {
///     Some(schema) -> schema <> "." <> get_table_name(table)
///     None -> get_table_name(table)
///   }
/// }
/// ```
pub fn get_table_schema(table: Table) -> Option(String) {
  get_schema(table.hidden)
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
