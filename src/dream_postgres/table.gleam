//// The table that `copy.run_copy_from` stores its rows in, found through the
//// search path or named in a schema.

import dream_postgres/internal/copy/request.{get_name_from_table, get_schema}
import gleam/option.{type Option}

/// The table that `copy.run_copy_from` stores its rows in.
pub opaque type Table {
  Table(hidden: request.Table)
}

/// A table found through the search path, such as `table("users")`. The
/// name is one identifier: a dot in it is part of the name, not a schema.
///
/// ### Store users with one COPY <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/copy_users.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/codec.{type Field, field, int, nullable, text}
/// import dream_postgres/copy.{run_copy_from}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
/// import dream_postgres/row.{type Row, column, row}
/// import dream_postgres/table.{table}
/// import gleam/option.{type Option}
///
/// pub type User {
///   User(id: Int, email: Option(String))
/// }
///
/// /// Reads the columns id and email, in this order, into a User.
/// pub fn user_row() -> Row(User) {
///   use id <- column(int)
///   use email <- column(nullable(text))
///   row(User(id:, email:))
/// }
///
/// /// The fields of a user for `copy_from`, in the order of the columns.
/// pub fn user_fields(user: User) -> List(Field) {
///   [field(int, user.id), field(nullable(text), user.email)]
/// }
///
/// pub fn load_users(
///   users: List(User),
///   connection: Connection,
/// ) -> Result(Int, Error(PostgresError)) {
///   run_copy_from(
///     connection,
///     into: table("users"),
///     columns: ["id", "email"],
///     rows: users,
///     write: user_fields,
///   )
/// }
/// ```
pub fn table(name: String) -> Table {
  request.table(name)
  |> Table
}

/// A table in a schema, such as `create_table_in_schema("billing", "invoices")`.
/// The schema and the name are each quoted on their own.
///
/// ### Store rows in a table of a schema <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/load_invoice_totals.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/codec.{type Field, field, int}
/// import dream_postgres/copy.{run_copy_from}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
/// import dream_postgres/table.{create_table_in_schema}
///
/// /// Stores one invoice row for each total, in the table `invoices` of the
/// /// schema `billing`.
/// pub fn load_invoice_totals(
///   totals: List(Int),
///   connection: Connection,
/// ) -> Result(Int, Error(PostgresError)) {
///   run_copy_from(
///     connection,
///     into: create_table_in_schema("billing", "invoices"),
///     columns: ["total"],
///     rows: totals,
///     write: total_fields,
///   )
/// }
///
/// fn total_fields(total: Int) -> List(Field) {
///   [field(int, total)]
/// }
/// ```
pub fn create_table_in_schema(schema: String, name: String) -> Table {
  request.create_table_in_schema(schema, name)
  |> Table
}

/// Gets the name of a table, without its schema.
///
/// Returns `"invoices"` for `create_table_in_schema("billing", "invoices")`.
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
/// Returns `Some("billing")` for `create_table_in_schema("billing", "invoices")`,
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
