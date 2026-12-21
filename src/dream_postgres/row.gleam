//// How to read one row of a result into a value: the columns in order, by
//// position or by name, or a result of one column. A codec of a composite
//// type reads its value with a row reader too.

import dream_postgres/codec.{
  type Codec, type Field, codec_to_hidden, hidden_to_codec,
}
import dream_postgres/internal/codec/composite
import dream_postgres/internal/codec/fields.{serialize_hidden_fields}
import dream_postgres/internal/row/reader

/// How to read one row of a result into a value.
pub opaque type Row(a) {
  Row(hidden: reader.Row(a))
}

/// The hidden reader inside the row reader, for the modules of this
/// package.
@internal
pub fn row_to_hidden(reader: Row(a)) -> reader.Row(a) {
  reader.hidden
}

/// Reads the next column with the codec. A reader that uses `column` reads
/// every column, in order.
///
/// ### A row reader for users <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/user_row.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/codec.{int, text}
/// import dream_postgres/row.{type Row, column, row}
///
/// pub type User {
///   User(id: Int, email: String, name: String)
/// }
///
/// /// Reads the columns id, email and name, in this order, into a User.
/// pub fn user_row() -> Row(User) {
///   use id <- column(int)
///   use email <- column(text)
///   use name <- column(text)
///   row(User(id:, email:, name:))
/// }
/// ```
pub fn column(codec: Codec(a), next: fn(a) -> Row(b)) -> Row(b) {
  codec
  |> codec_to_hidden
  |> reader.column(next_hidden_row(_, next))
  |> Row
}

/// Reads the column at a position. Positions count from 1, like `$1`.
///
/// ### Read columns by position and by name <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/user_names.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/codec.{int, text}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
/// import dream_postgres/query.{all, query}
/// import dream_postgres/row.{get_column_at, get_column_named, row}
///
/// /// Gives the id and the name of each user. The reader reads the first
/// /// column by position and the name column by name, and skips the email.
/// pub fn user_names(
///   connection: Connection,
/// ) -> Result(List(#(Int, String)), Error(PostgresError)) {
///   let id_and_name = {
///     use id <- get_column_at(1, int)
///     use name <- get_column_named("name", text)
///     row(#(id, name))
///   }
///   "SELECT id, email, name FROM users ORDER BY id"
///   |> query
///   |> all(id_and_name, connection)
/// }
/// ```
pub fn get_column_at(
  position: Int,
  codec: Codec(a),
  next: fn(a) -> Row(b),
) -> Row(b) {
  reader.get_column_at(position, codec_to_hidden(codec), next_hidden_row(
    _,
    next,
  ))
  |> Row
}

/// Reads the column with this name. The name must belong to one column
/// only.
///
/// ### Read columns by position and by name <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/user_names.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/codec.{int, text}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
/// import dream_postgres/query.{all, query}
/// import dream_postgres/row.{get_column_at, get_column_named, row}
///
/// /// Gives the id and the name of each user. The reader reads the first
/// /// column by position and the name column by name, and skips the email.
/// pub fn user_names(
///   connection: Connection,
/// ) -> Result(List(#(Int, String)), Error(PostgresError)) {
///   let id_and_name = {
///     use id <- get_column_at(1, int)
///     use name <- get_column_named("name", text)
///     row(#(id, name))
///   }
///   "SELECT id, email, name FROM users ORDER BY id"
///   |> query
///   |> all(id_and_name, connection)
/// }
/// ```
pub fn get_column_named(
  name: String,
  codec: Codec(a),
  next: fn(a) -> Row(b),
) -> Row(b) {
  reader.get_column_named(name, codec_to_hidden(codec), next_hidden_row(_, next))
  |> Row
}

/// The value of a row, after its columns are read.
///
/// ### A row reader for users <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/user_row.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/codec.{int, text}
/// import dream_postgres/row.{type Row, column, row}
///
/// pub type User {
///   User(id: Int, email: String, name: String)
/// }
///
/// /// Reads the columns id, email and name, in this order, into a User.
/// pub fn user_row() -> Row(User) {
///   use id <- column(int)
///   use email <- column(text)
///   use name <- column(text)
///   row(User(id:, email:, name:))
/// }
/// ```
pub fn row(value: a) -> Row(a) {
  reader.row(value)
  |> Row
}

/// Reads a result of one column with the codec.
///
/// ### A query with no name <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/unnamed_query.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/codec.{int}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
/// import dream_postgres/query.{one, query}
/// import dream_postgres/row.{single}
///
/// /// This query has no name, so its span is named after the operation and
/// /// the database, for example `SELECT app`.
/// pub fn count_users(
///   connection: Connection,
/// ) -> Result(Int, Error(PostgresError)) {
///   query("SELECT count(*) FROM users")
///   |> one(single(int), connection)
/// }
/// ```
pub fn single(codec: Codec(a)) -> Row(a) {
  codec
  |> codec_to_hidden
  |> reader.single
  |> Row
}

/// A codec of a composite type. It reads a value with a row reader, the
/// same as a row of a query, and writes it as a list of fields in the
/// type's order. Each field's codec must use the binary format, as every
/// codec of `codec` does except `custom`.
///
/// ### A codec of a composite type <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/address_codec.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/codec.{type Codec, type Field, field, nullable, text}
/// import dream_postgres/row.{column, composite, row}
/// import gleam/option.{type Option, None}
///
/// /// The values of the PostgreSQL composite type
/// /// `CREATE TYPE address AS (street text, city text)`.
/// pub type Address {
///   Address(street: String, city: Option(String))
/// }
///
/// /// Reads an address with a row reader, and writes it as its fields in the
/// /// order of the type.
/// pub fn address_codec() -> Codec(Address) {
///   composite(
///     "address",
///     read: {
///       use street <- column(text)
///       use city <- column(nullable(text))
///       row(Address(street:, city:))
///     },
///     write: address_fields,
///     placeholder: Address(street: "", city: None),
///   )
/// }
///
/// fn address_fields(address: Address) -> List(Field) {
///   [field(text, address.street), field(nullable(text), address.city)]
/// }
/// ```
pub fn composite(
  type_name: String,
  read reader: Row(a),
  write to_fields: fn(a) -> List(Field),
  placeholder placeholder: a,
) -> Codec(a) {
  composite.composite(
    type_name:,
    read: reader.hidden,
    write: serialize_hidden_fields(_, to_fields),
    placeholder:,
  )
  |> hidden_to_codec
}

/// The hidden reader that the next step of a reader gives for a value.
fn next_hidden_row(value: a, next: fn(a) -> Row(b)) -> reader.Row(b) {
  next(value).hidden
}
