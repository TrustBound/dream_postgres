//// Queries: the SQL, an optional name, and the parameters with their
//// codecs. The module `dream_postgres/query` gives the public functions. Before
//// a query runs, its parameters are checked against the types that the
//// server gave in the prepared statement's description, then written.

import dream_postgres/error.{
  type Reason, EncodeFailed, ParameterCountMismatch, ParameterTypeMismatch,
}
import dream_postgres/internal/codec/codec_type.{
  type Codec, type Origin, type ReadIssue, SecretValue, coerce,
}
import dream_postgres/internal/codec/value_reading.{type TypeLookup}
import dream_postgres/internal/driver/message.{
  type Format, BinaryFormat, TextFormat,
}
import dream_postgres/raw.{type Cell, type TypeDescription, Binary, Null, Text}
import gleam/dynamic.{type Dynamic}
import gleam/list.{index_map, length, reverse, try_each, try_map, zip}
import gleam/option.{type Option, None, Some}
import gleam/result.{map_error, try}

/// A query: the SQL, the parameters, and an optional name for errors and
/// logs.
pub opaque type Query {
  Query(sql: String, name: Option(String), parameters: List(Value))
}

/// A value with its codec, for a parameter of a query or a field of a
/// composite value. The value itself is held only inside the functions
/// that check, write and read it, so `string.inspect` of a value shows its
/// codec and its sensitivity, never the value.
pub opaque type Value {
  Value(
    codec_name: String,
    /// The value, for `read`. A function, so that `string.inspect` does
    /// not show it.
    content: fn() -> Dynamic,
    /// What the value is, as its codec tells a reader.
    origin: Origin,
    format: Format,
    sensitivity: Sensitivity,
    accepts: fn(TypeDescription, TypeLookup) -> Bool,
    encode: fn(TypeDescription, TypeLookup) -> Result(Cell, String),
    /// What the value was written as, for the copy of a request that a
    /// recorder keeps: `None` until `written_as` or `written_secret` sets
    /// it.
    written: Option(Written),
  )
}

/// What a value was written as, with the type of its parameter or column.
pub type Written {
  /// The cell of a value that is not secret.
  WrittenCell(type_description: TypeDescription, cell: Cell)
  /// A secret value: the copy keeps no cell of it.
  WrittenSecret(type_description: TypeDescription)
}

/// Whether a recorder may save a value.
pub type Sensitivity {
  /// The recorder saves the written bytes of the value.
  NotSecret
  /// The recorder saves only that the value is secret, and its codec.
  Secret
}

/// What a watched value did while it was checked and written.
pub type WriteEvent {
  /// The value was checked against the type of its parameter or column.
  TypeChecked(type_description: TypeDescription)
  /// The codec looked up a part type, such as the element type of an
  /// array.
  TypeLookedUp(type_description: TypeDescription)
  /// The value was written to the cell.
  Written(cell: Cell)
  /// A secret value was written. The cell is not given, so a watcher
  /// cannot keep it.
  SecretWritten(codec_name: String)
}

/// The parameters of a query, written for the Bind message.
pub type WrittenParameters {
  WrittenParameters(formats: List(Format), values: List(Cell))
}

/// A query of the SQL, with no parameters yet.
pub fn query(sql: String) -> Query {
  Query(sql:, name: None, parameters: [])
}

/// Adds the next parameter: the first call gives `$1`, the next `$2`.
pub fn parameter(query: Query, codec: Codec(a), value: a) -> Query {
  Query(..query, parameters: [get_value_of(codec, value), ..query.parameters])
}

/// Adds the next parameter as `parameter` does, and marks it secret: a
/// live run sends it as any other parameter, and a recorder never saves
/// its value.
pub fn add_secret_parameter(query: Query, codec: Codec(a), value: a) -> Query {
  Query(..query, parameters: [
    Value(..get_value_of(codec, value), sensitivity: Secret),
    ..query.parameters
  ])
}

/// Gives the query a name, which errors and logs show with the SQL.
pub fn named(query: Query, name: String) -> Query {
  Query(..query, name: Some(name))
}

/// The SQL of the query.
pub fn sql(query: Query) -> String {
  query.sql
}

/// The name of the query, if it has one.
pub fn name(query: Query) -> Option(String) {
  query.name
}

/// The parameters of the query, `$1` first.
pub fn values(query: Query) -> List(Value) {
  reverse(query.parameters)
}

/// The number of parameters of the query.
pub fn get_parameter_count(query: Query) -> Int {
  length(query.parameters)
}

/// A value with its codec.
pub fn get_value_of(codec: Codec(a), value: a) -> Value {
  Value(
    codec_name: codec_type.name(codec),
    content: fn() { coerce(value) },
    origin: codec_type.origin(codec),
    format: codec_type.format(codec),
    sensitivity: NotSecret,
    accepts: fn(description, lookup) {
      codec_type.accepts(codec, description, lookup)
    },
    encode: fn(description, lookup) {
      codec_type.encode(codec, value, description, lookup)
    },
    written: None,
  )
}

/// The value with the cell it was written as, for the copy of a request
/// that a recorder keeps. A secret value keeps only the type.
pub fn get_written_as(
  value: Value,
  type_description: TypeDescription,
  cell: Cell,
) -> Value {
  case value.sensitivity {
    NotSecret ->
      Value(..value, written: Some(WrittenCell(type_description:, cell:)))
    Secret -> get_written_secret(value, type_description)
  }
}

/// The secret value with the type it was written as. The copy keeps no
/// cell of it.
pub fn get_written_secret(
  value: Value,
  type_description: TypeDescription,
) -> Value {
  Value(..value, written: Some(WrittenSecret(type_description:)))
}

/// What the value was written as, or `None` before it is fixed.
pub fn written(value: Value) -> Option(Written) {
  value.written
}

/// The value with its written cell changed. A secret value, and a value
/// that is not written yet, do not change.
pub fn apply_cell_change(
  value: Value,
  change: fn(TypeDescription, Cell) -> Cell,
) -> Value {
  case value.written {
    Some(WrittenCell(type_description:, cell:)) ->
      get_written_as(value, type_description, change(type_description, cell))
    Some(WrittenSecret(..)) | None -> value
  }
}

/// The value, with a watcher that gets each check, type lookup and write
/// of it. The value checks and writes as before. The write of a secret
/// value gives `SecretWritten`, with no cell.
pub fn watch(value: Value, watcher: fn(WriteEvent) -> Nil) -> Value {
  Value(
    ..value,
    accepts: fn(description, lookup) {
      validate_watched_value(description, lookup, watcher, value)
    },
    encode: fn(description, lookup) {
      serialize_watched_value(description, lookup, value, watcher)
    },
  )
}

/// The name of the codec of a value.
pub fn format_codec_name(value: Value) -> String {
  value.codec_name
}

/// The value and its origin, as a part of a composite value that a
/// composite codec reads.
pub fn part(value: Value) -> #(Dynamic, Origin) {
  #(value.content(), value.origin)
}

/// The value as the codec's type. A secret value is never read, and a
/// value of another type is an error.
pub fn read(value: Value, codec: Codec(a)) -> Result(a, ReadIssue) {
  case value.sensitivity {
    Secret -> Error(SecretValue)
    NotSecret -> codec_type.read(codec, value.content(), value.origin)
  }
}

/// Checks each parameter's codec against the type the server gave it, in
/// order, then writes each value.
pub fn serialize_parameters(
  query: Query,
  types: List(TypeDescription),
  lookup: TypeLookup,
) -> Result(WrittenParameters, Reason) {
  serialize_values(values(query), types, lookup)
}

/// Checks values against their types, in order: the count, and that each
/// codec takes the type of its parameter. Nothing is written, so the
/// values themselves do not matter, only their codecs.
pub fn validate_values(
  values: List(Value),
  types: List(TypeDescription),
  lookup: TypeLookup,
) -> Result(Nil, Reason) {
  let expected = length(types)
  let got = length(values)
  use Nil <- try(case expected == got {
    True -> Ok(Nil)
    False -> Error(ParameterCountMismatch(expected:, got:))
  })
  try_each(get_numbered_values(values, types), validate_type(_, lookup))
}

/// Checks and writes values against their types, in order. A composite
/// codec writes its fields with it too.
pub fn serialize_values(
  values: List(Value),
  types: List(TypeDescription),
  lookup: TypeLookup,
) -> Result(WrittenParameters, Reason) {
  use Nil <- try(validate_values(values, types, lookup))
  use cells <- try(
    try_map(get_numbered_values(values, types), serialize_value(_, lookup)),
  )
  let formats =
    zip(values, cells)
    |> list.map(get_value_format)
  Ok(WrittenParameters(formats:, values: cells))
}

fn write_event(value: Value, cell: Cell) -> WriteEvent {
  case value.sensitivity {
    NotSecret -> Written(cell:)
    Secret -> SecretWritten(codec_name: value.codec_name)
  }
}

// Each value with its type and its position, which counts from 1 like `$1`.
fn get_numbered_values(
  values: List(Value),
  types: List(TypeDescription),
) -> List(#(Int, Value, TypeDescription)) {
  zip(values, types)
  |> index_map(get_numbered_parameter)
}

// The format of a written value is the format of its bytes. A NULL has no
// bytes, and takes the codec's format.
fn cell_format(value: Cell, codec_format: Format) -> Format {
  case value {
    Binary(..) -> BinaryFormat
    Text(..) -> TextFormat
    Null -> codec_format
  }
}

fn validate_type(
  numbered: #(Int, Value, TypeDescription),
  lookup: TypeLookup,
) -> Result(Nil, Reason) {
  let #(position, value, description) = numbered
  case value.accepts(description, lookup) {
    True -> Ok(Nil)
    False ->
      Error(ParameterTypeMismatch(
        position:,
        database_type: description.name,
        codec: value.codec_name,
      ))
  }
}

fn serialize_value(
  numbered: #(Int, Value, TypeDescription),
  lookup: TypeLookup,
) -> Result(Cell, Reason) {
  let #(position, value, description) = numbered
  value.encode(description, lookup)
  |> map_error(fn(reason) { EncodeFailed(position:, reason:) })
}

fn record_lookup(type_description, watcher) {
  watcher(TypeLookedUp(type_description))
  type_description
}

fn get_watched_type(type_id, lookup, watcher) {
  lookup(type_id)
  |> result.map(record_lookup(_, watcher))
}

fn validate_watched_value(description, lookup, watcher, value: Value) {
  watcher(TypeChecked(description))
  value.accepts(description, get_watched_type(_, lookup, watcher))
}

fn record_write(cell, watcher, value) {
  watcher(write_event(value, cell))
  cell
}

fn serialize_watched_value(description, lookup, value: Value, watcher) {
  value.encode(description, get_watched_type(_, lookup, watcher))
  |> result.map(record_write(_, watcher, value))
}

fn get_value_format(pair: #(Value, Cell)) {
  cell_format(pair.1, { pair.0 }.format)
}

fn get_numbered_parameter(pair: #(Value, TypeDescription), index) {
  #(index + 1, pair.0, pair.1)
}
