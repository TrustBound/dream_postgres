//// The codec of a composite type, in PostgreSQL's binary format
//// (`record_send` and `record_recv` in PostgreSQL's source): the number
//// of fields (32 bits), then for each field its type OID (32 bits), its
//// length (32 bits, -1 for NULL) and its bytes. Every field is in binary,
//// so each field's codec must use the binary format.
////
//// The codec reads a value with a row reader, the same as a row of a
//// query, and writes it as a list of fields in the type's order.

import dream_postgres/internal/codec/codec_type.{
  type Codec, type Origin, type ReadIssue, FieldsOrigin, NotSameType,
  ReadByParts, coerce, new,
}
import dream_postgres/internal/codec/value_reading.{
  type DecodeIssue, type TypeLookup, Malformed, NullValue, OutOfRange,
  serialize_binary_bytes,
}
import dream_postgres/internal/driver/message.{BinaryFormat}
import dream_postgres/internal/error/failure.{format_reason_message}
import dream_postgres/internal/query/definition.{
  type Value, part, serialize_values,
}
import dream_postgres/internal/row/reader.{
  type DescribedColumn, type Row, DescribedColumn,
}
import dream_postgres/raw.{
  type Cell, type TypeDescription, Array, Base, Binary, ColumnDescription,
  Composite, Domain, Enum, Multirange, Null, Pseudo, Range, Text,
}
import gleam/bit_array.{byte_size}
import gleam/dynamic.{type Dynamic}
import gleam/int.{to_string}
import gleam/list.{reverse, try_fold, try_map, zip}
import gleam/result.{map_error, replace_error, try, unwrap}

/// A codec of the composite type `type_name`.
pub fn composite(
  type_name type_name: String,
  read reader: Row(a),
  write to_fields: fn(a) -> List(Value),
  placeholder placeholder: a,
) -> Codec(a) {
  new(
    name: type_name,
    gleam_type: type_name,
    format: BinaryFormat,
    accepts: fn(description, lookup) {
      accepts(type_name, reader, description, lookup)
    },
    encode: fn(value, description, lookup) {
      serialize_composite(value, description, lookup, to_fields, type_name)
    },
    decode: fn(value, description, lookup) {
      deserialize_composite(value, description, lookup, reader, type_name)
    },
    placeholder:,
    reading: ReadByParts(
      origin: FieldsOrigin(type_name:, parts: fn(content) {
        get_composite_parts(to_fields, content)
      }),
      read: fn(content, origin) {
        parse_composite(type_name, reader, content, origin)
      },
    ),
  )
}

fn get_composite_parts(
  to_fields: fn(a) -> List(Value),
  content: Dynamic,
) -> List(#(Dynamic, Origin)) {
  coerce(content)
  |> to_fields
  |> list.map(part)
}

// A composite parameter reads as this codec's type when it is a value of a
// composite type of the same name, and the reader reads each of its parts.
fn parse_composite(
  type_name: String,
  reader: Row(a),
  content: Dynamic,
  origin: Origin,
) -> Result(a, ReadIssue) {
  case origin {
    FieldsOrigin(type_name: field_type_name, parts:)
      if field_type_name == type_name
    -> reader.parse_parts(reader, parts(content))
    _ -> Error(NotSameType)
  }
}

// A part of a composite value is read like a column of a row, so the
// messages of the row readers name its fields as columns. The type name in
// front says which composite value they belong to.
fn create_name_issue(type_name: String, issue: DecodeIssue) -> DecodeIssue {
  case issue {
    Malformed(reason:) -> Malformed(type_name <> ": " <> reason)
    NullValue | OutOfRange(..) -> issue
  }
}

// The fields of a composite type, each with the description of its type.
fn get_described_fields(
  description: TypeDescription,
  lookup: TypeLookup,
) -> Result(List(DescribedColumn), String) {
  case description.kind {
    Composite(fields:) ->
      try_map(fields, fn(field) { create_field_description(field, lookup) })
    Base
    | Enum(..)
    | Domain(..)
    | Range(..)
    | Multirange(..)
    | Array(..)
    | Pseudo -> Error(description.name <> " is not a composite type")
  }
}

fn create_field_description(
  field: #(String, Int),
  lookup: TypeLookup,
) -> Result(DescribedColumn, String) {
  let #(name, type_id) = field
  lookup(type_id)
  |> result.map(fn(type_description) {
    DescribedColumn(
      column: ColumnDescription(
        name:,
        type_id:,
        type_modifier: -1,
        table_id: 0,
        column_number: 0,
      ),
      type_description:,
    )
  })
  |> replace_error(
    "the type "
    <> to_string(type_id)
    <> " of the field "
    <> name
    <> " is not known",
  )
}

fn accepts(
  type_name: String,
  reader: Row(a),
  description: TypeDescription,
  lookup: TypeLookup,
) -> Bool {
  description.name == type_name
  && {
    get_described_fields(description, lookup)
    |> replace_error(Nil)
    |> try(validate_fields(_, reader, lookup))
    |> result.map(reader.is_binary_only)
    |> unwrap(False)
  }
}

fn encode(
  fields: List(Value),
  description: TypeDescription,
  lookup: TypeLookup,
) -> Result(Cell, String) {
  use described <- try(get_described_fields(description, lookup))
  let types = list.map(described, get_field_type)
  use written <- try(
    serialize_values(fields, types, lookup)
    |> map_error(format_reason_message),
  )
  use body <- try(
    zip(described, written.values)
    |> try_fold(<<>>, serialize_field),
  )
  Ok(Binary(<<{ list.length(described) }:size(32), body:bits>>))
}

fn serialize_field(
  body: BitArray,
  field: #(DescribedColumn, Cell),
) -> Result(BitArray, String) {
  let #(described, value) = field
  let type_id = described.column.type_id
  serialize_composite_field(value, body, type_id, described)
}

fn decode(
  reader: Row(a),
  value: Cell,
  description: TypeDescription,
  lookup: TypeLookup,
) -> Result(a, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  use described <- try(
    get_described_fields(description, lookup) |> map_error(Malformed),
  )
  use cells <- try(case bytes {
    <<count:size(32), rest:bits>> -> deserialize_fields(rest, count, [])
    _ -> Error(Malformed("the composite value is cut short"))
  })
  reader.check(reader, described, lookup)
  |> try(reader.read(_, cells, lookup))
  |> map_error(create_malformed)
}

fn deserialize_fields(
  bytes: BitArray,
  remaining: Int,
  cells: List(Cell),
) -> Result(List(Cell), DecodeIssue) {
  case remaining, bytes {
    0, <<>> -> Ok(reverse(cells))
    0, _ ->
      Error(Malformed("the composite value has bytes after its last field"))
    _, <<_type_id:size(32), -1:signed-size(32), rest:bits>> ->
      deserialize_fields(rest, remaining - 1, [Null, ..cells])
    _,
      <<
        _type_id:size(32),
        length:size(32),
        field:bytes-size(length),
        rest:bits,
      >>
    -> deserialize_fields(rest, remaining - 1, [Binary(field), ..cells])
    _, _ -> Error(Malformed("the fields of the composite value are cut short"))
  }
}

fn format_type_error(reason, type_name) {
  type_name <> ": " <> reason
}

fn serialize_composite(value, description, lookup, to_fields, type_name) {
  encode(to_fields(value), description, lookup)
  |> map_error(format_type_error(_, type_name))
}

fn deserialize_composite(value, description, lookup, reader, type_name) {
  decode(reader, value, description, lookup)
  |> map_error(fn(issue) { create_name_issue(type_name, issue) })
}

fn validate_fields(fields, reader, lookup) {
  reader.check(reader, fields, lookup) |> replace_error(Nil)
}

fn get_field_type(field: DescribedColumn) {
  field.type_description
}

fn create_malformed(reason) {
  Malformed(format_reason_message(reason))
}

fn serialize_composite_field(
  value: Cell,
  body: BitArray,
  type_id: Int,
  described: DescribedColumn,
) {
  case value {
    Binary(bytes:) ->
      Ok(<<
        body:bits,
        type_id:size(32),
        { byte_size(bytes) }:size(32),
        bytes:bits,
      >>)
    Null -> Ok(<<body:bits, type_id:size(32), -1:size(32)>>)
    Text(..) ->
      Error(
        "the field "
        <> described.column.name
        <> " has a codec in the text format, and a composite field needs one in the binary format",
      )
  }
}
