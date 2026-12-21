//// How to read one row of a result into a value: the columns in order, by
//// position or by name, or a result of one column. A codec of a composite
//// type reads its value with a row reader too.

import dream_postgres/codec.{
  type Codec, type Field, codec_to_hidden, hidden_to_codec,
  serialize_hidden_fields,
}
import dream_postgres/internal/codec/composite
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
pub fn column(codec: Codec(a), next: fn(a) -> Row(b)) -> Row(b) {
  codec
  |> codec_to_hidden
  |> reader.column(next_hidden_row(_, next))
  |> Row
}

/// Reads the column at a position. Positions count from 1, like `$1`.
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
pub fn get_column_named(
  name: String,
  codec: Codec(a),
  next: fn(a) -> Row(b),
) -> Row(b) {
  reader.get_column_named(name, codec_to_hidden(codec), next_hidden_row(_, next))
  |> Row
}

/// The value of a row, after its columns are read.
pub fn row(value: a) -> Row(a) {
  reader.row(value)
  |> Row
}

/// Reads a result of one column with the codec.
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
