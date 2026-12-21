//// Binary `COPY`: store many rows in a table, or read the rows of a query
//// one at a time.

import dream_errors.{type Error}
import dream_postgres/codec.{type Field}
import dream_postgres/error.{type PostgresError}
import dream_postgres/internal/codec/fields.{serialize_hidden_fields}
import dream_postgres/internal/copy/executor.{copy_from, copy_from_sql, copy_to}
import dream_postgres/internal/error/failure.{failure}
import dream_postgres/internal/pool/connection_state.{
  copy_from_end, copy_to_end, get_chain_of, hold, secret_free_error,
}
import dream_postgres/internal/query/definition.{name, sql}
import dream_postgres/pool.{type Connection, connection_to_hidden}
import dream_postgres/query.{type Query, query_to_hidden}
import dream_postgres/row.{type Row, row_to_hidden}
import dream_postgres/table.{type Table, table_to_hidden}
import gleam/option.{None, Some}
import gleam/result.{flatten, map_error}

/// Stores rows in a table with one binary `COPY ... FROM STDIN`, and gives
/// the number of rows stored. It is the fastest way to load many rows.
///
/// `table` and each name of `columns` are quoted as PostgreSQL
/// identifiers, so each is the exact name: `"Users"` is not `"users"`, and
/// a dot is part of the name. A table of another schema than the search
/// path finds is not reachable by name.
///
/// `write` gives the fields of a row, one for each column in order, with
/// `codec.field`. Before the COPY starts, the types of the columns come
/// from the server and the first row is checked against them like the
/// parameters of a query, so a codec that does not take its column's type
/// fails with `ParameterTypeMismatch` and sends nothing. A binary COPY
/// needs codecs in the binary format, so a value of `codec.custom` fails
/// with `CopyNeedsBinaryCodec`. When any row fails, the COPY ends with no
/// row stored.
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
pub fn run_copy_from(
  connection: Connection,
  into table: Table,
  columns columns: List(String),
  rows rows: List(a),
  write write: fn(a) -> List(Field),
) -> Result(Int, Error(PostgresError)) {
  hold(connection_to_hidden(connection), run: run_copy_writer(
    _,
    table,
    columns,
    rows,
    write,
  ))
  |> flatten
  |> map_error(failure(
    None,
    Some(copy_from_sql(table_to_hidden(table), columns)),
    _,
  ))
  |> map_error(secret_free_error(_, connection_to_hidden(connection)))
}

/// Reads the rows of a query with one binary `COPY (...) TO STDOUT`, and
/// folds over them: `with` takes the value so far and each row in order,
/// starting `from` the first value. The rows are read one at a time, so
/// the whole result is never in memory.
///
/// The query is prepared first, and the reader is checked against its
/// columns as for `all`. PostgreSQL takes no parameters in a COPY, so a
/// query with parameters fails with `CopyQueryHasParameters` and sends
/// nothing. A binary COPY needs codecs in the binary format, so a reader
/// that reads with `codec.custom` fails with `CopyNeedsBinaryCodec`. A row
/// that the reader cannot read stops the COPY with its reason.
///
/// ### Read every user with one COPY <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/export_users.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/copy.{run_copy_to}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
/// import dream_postgres/query.{query}
/// import gleam/list.{prepend, reverse}
/// import gleam/result.{map}
/// import snippets/copy_users.{type User, user_row}
///
/// pub fn export_users(
///   connection: Connection,
/// ) -> Result(List(User), Error(PostgresError)) {
///   run_copy_to(
///     query("SELECT id, email FROM users ORDER BY id"),
///     connection,
///     read: user_row(),
///     from: [],
///     with: prepend,
///   )
///   |> map(reverse)
/// }
/// ```
pub fn run_copy_to(
  query: Query,
  connection: Connection,
  read reader: Row(a),
  from initial: accumulator,
  with fold: fn(accumulator, a) -> accumulator,
) -> Result(accumulator, Error(PostgresError)) {
  hold(connection_to_hidden(connection), run: run_copy_reader(
    _,
    query,
    reader,
    initial,
    fold,
  ))
  |> flatten
  |> map_error(failure(
    name(query_to_hidden(query)),
    Some(sql(query_to_hidden(query))),
    _,
  ))
  |> map_error(secret_free_error(_, connection_to_hidden(connection)))
}

fn run_copy_writer(held, table, columns, rows, write) {
  copy_from(
    get_chain_of(held),
    copy_from_end(_, held),
    table_to_hidden(table),
    columns,
    rows,
    serialize_hidden_fields(_, write),
  )
}

fn run_copy_reader(held, query, reader, initial, fold) {
  copy_to(
    get_chain_of(held),
    copy_to_end(_, held),
    query_to_hidden(query),
    row_to_hidden(reader),
    initial,
    fold,
  )
}
