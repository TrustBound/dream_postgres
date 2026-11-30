//// A codec writes one Gleam type as a PostgreSQL value, and reads it back.
////
//// The same codec gives a parameter and reads a column:
////
//// ### Give an array parameter <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/existing_post_ids.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
////
//// ```gleam
//// import dream_errors.{type Error}
//// import dream_postgres/codec.{array, int}
//// import dream_postgres/error.{type PostgresError}
//// import dream_postgres/pool.{type Connection}
//// import dream_postgres/query.{all, parameter, query}
//// import dream_postgres/row.{single}
////
//// /// The ids of the list that a post has.
//// pub fn existing_post_ids(
////   connection: Connection,
////   ids: List(Int),
//// ) -> Result(List(Int), Error(PostgresError)) {
////   "SELECT id FROM posts WHERE id = any($1) ORDER BY id"
////   |> query
////   |> parameter(array(int), ids)
////   |> all(single(int), connection)
//// }
//// ```
////
//// Before a query runs, Dream Postgres compares each codec with the type
//// that PostgreSQL gives the parameter or the column. A codec that does not
//// take that type stops the query before anything runs.

import dream_postgres/internal/codec/array
import dream_postgres/internal/codec/codec_type.{
  accepts_function, decode_function, encode_function, new,
}
import dream_postgres/internal/codec/composite
import dream_postgres/internal/codec/hstore
import dream_postgres/internal/codec/range as range_codecs
import dream_postgres/internal/codec/value_reading.{
  type DecodeIssue, Malformed, utf8_text,
}
import dream_postgres/internal/driver/message.{BinaryFormat, TextFormat}
import dream_postgres/internal/query/definition
import dream_postgres/internal/row/reader.{type Row}
import dream_postgres/range.{type Range}
import dream_postgres/raw.{
  type Cell, type TypeDescription, Array, Base, Binary, Composite, Domain, Enum,
  Multirange, Null, Pseudo, Range, Text,
}
import gleam/bit_array
import gleam/dict.{type Dict}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string

/// A codec of the Gleam type `a`: it writes `a` as a PostgreSQL value, and
/// reads it back.
pub opaque type Codec(a) {
  Codec(hidden: codec_type.Codec(a))
}

/// The hidden codec inside the codec, for the modules of this package.
@internal
pub fn codec_to_hidden(codec: Codec(a)) -> codec_type.Codec(a) {
  codec.hidden
}

/// A value of the codec's type, for a query that is built only to be
/// checked, such as a query of `boot_check.query_check`. A check uses the
/// codec of a parameter, never its value.
///
/// ### Make the checks of the queries of a module <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/user_checks.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/boot_check.{type QueryCheck, command_check, query_check}
/// import dream_postgres/codec.{codec_placeholder, int, text}
/// import dream_postgres/query.{named, parameter, query}
/// import dream_postgres/row.{column, row}
///
/// /// The checks of the queries of the user module. A check uses the codec of
/// /// each parameter, not its value, so each value is a placeholder.
/// pub fn queries() -> List(QueryCheck) {
///   [
///     query("SELECT id, email FROM users WHERE id = $1")
///       |> named("user.find")
///       |> parameter(int, codec_placeholder(int))
///       |> query_check({
///         use id <- column(int)
///         use email <- column(text)
///         row(#(id, email))
///       }),
///     query("DELETE FROM users WHERE id = $1")
///       |> named("user.delete")
///       |> parameter(int, codec_placeholder(int))
///       |> command_check,
///   ]
/// }
/// ```
pub fn codec_placeholder(codec: Codec(a)) -> a {
  codec_type.placeholder(codec.hidden)
}

// --- Combinators -------------------------------------------------------------

/// A codec that also takes NULL, as `None`.
pub fn nullable(inner: Codec(a)) -> Codec(Option(a)) {
  let hidden_inner = inner.hidden
  let inner_encode = encode_function(hidden_inner)
  let inner_decode = decode_function(hidden_inner)
  new(
    name: "nullable " <> codec_type.name(hidden_inner),
    gleam_type: "Option(" <> codec_type.gleam_type(hidden_inner) <> ")",
    format: codec_type.format(hidden_inner),
    accepts: accepts_function(hidden_inner),
    encode: fn(value, description, lookup) {
      case value {
        Some(present) -> inner_encode(present, description, lookup)
        None -> Ok(Null)
      }
    },
    decode: fn(value, description, lookup) {
      case value {
        Null -> Ok(None)
        Binary(..) | Text(..) ->
          inner_decode(value, description, lookup) |> result.map(Some)
      }
    },
    placeholder: None,
  )
  |> Codec
}

/// A codec of a one-dimensional array, as a `List`. An element that is NULL
/// needs a nullable element codec:
///
/// ### An array whose elements can be NULL <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/scores_codec.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/codec.{type Codec, array, int, nullable}
/// import gleam/option.{type Option}
///
/// /// A codec of `int4[]` whose elements can be NULL.
/// pub fn scores_codec() -> Codec(List(Option(Int))) {
///   array(nullable(int))
/// }
/// ```
pub fn array(element: Codec(a)) -> Codec(List(a)) {
  element.hidden
  |> array.array
  |> Codec
}

/// A codec of a PostgreSQL enum. The labels must be the labels of the
/// enum type in the database, all of them, or the check before the run
/// refuses the query.
///
/// ### A codec of an enum type <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/mood_codec.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/codec.{type Codec, enum}
///
/// /// The values of the PostgreSQL enum
/// /// `CREATE TYPE mood AS ENUM ('happy', 'sad')`.
/// pub type Mood {
///   Happy
///   Sad
/// }
///
/// /// Every label of the enum, each with its value.
/// pub fn mood_codec() -> Codec(Mood) {
///   enum("mood", #(Happy, "happy"), [#(Sad, "sad")])
/// }
/// ```
pub fn enum(
  type_name: String,
  first: #(a, String),
  rest: List(#(a, String)),
) -> Codec(a) {
  let values = [first, ..rest]
  let labels = list.map(values, fn(pair) { pair.1 })
  new(
    name: "enum " <> type_name,
    gleam_type: type_name,
    format: BinaryFormat,
    accepts: fn(description, _lookup) {
      accepts_enum(description, type_name, labels)
    },
    encode: fn(value, _description, _lookup) {
      encode_enum_label(values, value, type_name)
    },
    decode: fn(value, _description, _lookup) {
      use label <- result.try(utf8_text(value))
      decode_enum_label(values, label)
    },
    placeholder: first.0,
  )
  |> Codec
}

fn accepts_enum(
  description: TypeDescription,
  type_name: String,
  labels: List(String),
) -> Bool {
  case description.kind {
    Enum(labels: database_labels) ->
      description.name == type_name
      && list.sort(database_labels, string.compare)
      == list.sort(labels, string.compare)
    Base
    | Composite(..)
    | Domain(..)
    | Range(..)
    | Multirange(..)
    | Array(..)
    | Pseudo -> False
  }
}

fn encode_enum_label(
  values: List(#(a, String)),
  value: a,
  type_name: String,
) -> Result(Cell, String) {
  case list.find(values, fn(pair) { pair.0 == value }) {
    Ok(#(_, label)) -> Ok(Binary(bit_array.from_string(label)))
    Error(Nil) -> Error("the value is not one of the labels of " <> type_name)
  }
}

fn decode_enum_label(
  values: List(#(a, String)),
  label: String,
) -> Result(a, DecodeIssue) {
  case list.find(values, fn(pair) { pair.1 == label }) {
    Ok(#(found, _)) -> Ok(found)
    Error(Nil) ->
      Error(Malformed("the label " <> label <> " is not a label of the codec"))
  }
}

/// A codec of a type that Dream Postgres has no codec for, such as an
/// extension's type. It reads and writes the type's text form.
///
/// ### A codec of the ltree extension <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/ltree_codec.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/codec.{type Codec, custom}
/// import gleam/list
/// import gleam/string
///
/// /// A path of the ltree extension, such as `top.science.physics`.
/// pub type Path {
///   Path(labels: List(String))
/// }
///
/// pub fn ltree_codec() -> Codec(Path) {
///   custom(
///     type_name: "ltree",
///     to_text: path_to_string,
///     from_text: path_from_string,
///     placeholder: Path([]),
///   )
/// }
///
/// fn path_to_string(path: Path) -> String {
///   string.join(path.labels, ".")
/// }
///
/// fn path_from_string(text: String) -> Result(Path, String) {
///   let labels = string.split(text, ".")
///   case list.contains(labels, "") {
///     True -> Error("an ltree path has an empty label: " <> text)
///     False -> Ok(Path(labels))
///   }
/// }
/// ```
pub fn custom(
  type_name type_name: String,
  to_text to_text: fn(a) -> String,
  from_text from_text: fn(String) -> Result(a, String),
  placeholder placeholder: a,
) -> Codec(a) {
  new(
    name: type_name,
    gleam_type: type_name,
    format: TextFormat,
    accepts: fn(description, _lookup) { description.name == type_name },
    encode: fn(value, _description, _lookup) {
      Ok(Text(bit_array.from_string(to_text(value))))
    },
    decode: fn(value, _description, _lookup) {
      use text <- result.try(utf8_text(value))
      from_text(text) |> result.map_error(Malformed)
    },
    placeholder:,
  )
  |> Codec
}

// --- Built-in codecs ----------------------------------------------------------

/// `int2`, `int4`, `int8` and `oid`, as `Int`. A value that does not fit
/// the parameter's type is refused before the query is sent.
pub const int = Codec(hidden: codec_type.int)

/// `float4` and `float8`, as `Float`. `NaN` and the infinities, which a
/// `Float` cannot hold, give `OutOfRange`.
pub const float = Codec(hidden: codec_type.float)

/// `bool`, as `Bool`.
pub const bool = Codec(hidden: codec_type.bool)

/// `text`, `varchar`, `bpchar`, `char`, `name` and the extension type
/// `citext`, as `String`.
pub const text = Codec(hidden: codec_type.text)

/// `bytea`, as `BitArray`.
pub const bytea = Codec(hidden: codec_type.bytea)

/// `uuid`, as `dream_uuid.Uuid`.
pub const uuid = Codec(hidden: codec_type.uuid)

/// `numeric`, as its exact text, for example `"1234.5600"`, `"NaN"` or
/// `"Infinity"`. No digit is lost, and no float rounding happens. It uses
/// the binary format, so it also reads a numeric field of a composite.
pub const numeric = Codec(hidden: codec_type.numeric)

/// `json`, as a valid `Json` document.
pub const json = Codec(hidden: codec_type.json)

/// `jsonb`, as a valid `Json` document.
pub const jsonb = Codec(hidden: codec_type.jsonb)

/// `date`, as `gleam_time`'s `Date`. `infinity` and `-infinity` give
/// `OutOfRange`: read them with `date_or_infinite`.
pub const date = Codec(hidden: codec_type.date)

/// `date`, as a `MaybeInfinite(Date)`, which holds `infinity` too.
pub const date_or_infinite = Codec(hidden: codec_type.date_or_infinite)

/// `time`, as `gleam_time`'s `TimeOfDay`, to the microsecond.
pub const time = Codec(hidden: codec_type.time)

/// `timetz`, as a `TimeWithOffset`.
pub const time_with_offset = Codec(hidden: codec_type.time_with_offset)

/// `timestamp`, as `gleam_time`'s `Timestamp`, read as UTC. A value is
/// rounded to the nearest microsecond, as PostgreSQL stores it.
pub const timestamp = Codec(hidden: codec_type.timestamp_codec)

/// `timestamp`, as a `MaybeInfinite(Timestamp)`, which holds `infinity` too.
pub const timestamp_or_infinite = Codec(hidden: codec_type.timestamp_or_infinite)

/// `timestamptz`, as `gleam_time`'s `Timestamp`.
pub const timestamp_with_time_zone =
  Codec(hidden: codec_type.timestamp_with_time_zone)

/// `timestamptz`, as a `MaybeInfinite(Timestamp)`.
pub const timestamp_with_time_zone_or_infinite =
  Codec(hidden: codec_type.timestamp_with_time_zone_or_infinite)

/// `interval`, as an `Interval` of months, days and microseconds.
pub const interval = Codec(hidden: codec_type.interval)

/// `interval`, as a `MaybeInfinite(Interval)`, for the infinite intervals of
/// PostgreSQL 17 and later. PostgreSQL 16 has no infinite interval: it
/// reads `PositiveInfinity` as the largest finite interval.
pub const interval_or_infinite = Codec(hidden: codec_type.interval_or_infinite)

/// `inet` and `cidr`, as an `IpNetwork`. A `cidr` parameter with bits set
/// right of its prefix is refused before the query is sent.
pub const ip_network = Codec(hidden: codec_type.ip_network)

/// `macaddr` and `macaddr8`, as a `MacAddress`.
pub const mac_address = Codec(hidden: codec_type.mac_address)

/// `bit` and `varbit`, as a `BitArray` of exactly their bits.
pub const bit_string = Codec(hidden: codec_type.bit_string)

/// `tid`, as a `Tid`.
pub const tid = Codec(hidden: codec_type.tid_codec)

/// The extension type `hstore`, as a `Dict` of keys to values that can be
/// NULL. A function, because a constant cannot hold a `Dict`.
pub fn hstore() -> Codec(Dict(String, Option(String))) {
  hstore.hstore()
  |> Codec
}

/// `point`, as a `Point`.
pub const point = Codec(hidden: codec_type.point)

/// `line`, as a `Line`.
pub const line = Codec(hidden: codec_type.line)

/// `lseg`, as a `LineSegment`.
pub const line_segment = Codec(hidden: codec_type.line_segment)

/// `box`, as a `Box`.
pub const box = Codec(hidden: codec_type.box)

/// `path`, as a `Path`.
pub const path = Codec(hidden: codec_type.path)

/// `polygon`, as a `Polygon`.
pub const polygon = Codec(hidden: codec_type.polygon)

/// `circle`, as a `Circle`.
pub const circle = Codec(hidden: codec_type.circle)

/// A codec of a range of the element codec's type, for any range type
/// whose element the element codec takes:
///
/// ### A codec of a date range <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/booking_period_codec.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/codec.{type Codec, date, range}
/// import dream_postgres/range.{type Range}
/// import gleam/time/calendar.{type Date}
///
/// /// A codec of `daterange`.
/// pub fn booking_period_codec() -> Codec(Range(Date)) {
///   range(date)
/// }
/// ```
pub fn range(element: Codec(a)) -> Codec(Range(a)) {
  element.hidden
  |> range_codecs.range
  |> Codec
}

/// A codec of a multirange, as a list of ranges.
pub fn multirange(element: Codec(a)) -> Codec(List(Range(a))) {
  element.hidden
  |> range_codecs.multirange
  |> Codec
}

/// `tsvector`, as a list of lexemes.
pub const text_search_vector = Codec(hidden: codec_type.text_search_vector)

/// `tsquery`, as a `TsQuery`.
pub const text_search_query = Codec(hidden: codec_type.text_search_query)

/// The pgvector type `vector`, as a `Vector`.
pub const vector = Codec(hidden: codec_type.vector)

/// The pgvector type `halfvec`, as a `HalfVector`.
pub const half_vector = Codec(hidden: codec_type.half_vector)

/// The pgvector type `sparsevec`, as a `SparseVector`.
pub const sparse_vector = Codec(hidden: codec_type.sparse_vector)

/// A field of a composite value, with its codec, for the `write` function
/// of `composite`.
pub opaque type Field {
  Field(hidden: definition.Value)
}

/// The hidden value inside the field, for the modules of this package.
@internal
pub fn field_to_hidden(field: Field) -> definition.Value {
  field.hidden
}

/// The field of a hidden value, for the modules of this package.
@internal
pub fn hidden_to_field(hidden: definition.Value) -> Field {
  Field(hidden:)
}

/// A field of a composite value: its codec and its value. The fields go in
/// the order of the type's fields.
pub fn field(codec: Codec(a), value: a) -> Field {
  definition.value_of(codec.hidden, value)
  |> Field
}

/// A codec of a composite type. It reads a value with a row reader, the
/// same as a row of a query, and writes it as a list of fields in the
/// type's order. Each field's codec must use the binary format, as every
/// codec of this module does except `custom`.
///
/// ### A codec of a composite type <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/address_codec.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/codec.{
///   type Codec, type Field, composite, field, nullable, text,
/// }
/// import dream_postgres/row.{column, row}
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
    read: reader,
    write: write_hidden_fields(_, to_fields),
    placeholder:,
  )
  |> Codec
}

/// The fields of a value, as the hidden values that hidden code writes,
/// for the modules of this package.
@internal
pub fn write_hidden_fields(
  value: a,
  to_fields: fn(a) -> List(Field),
) -> List(definition.Value) {
  value
  |> to_fields
  |> list.map(field_to_hidden)
}
