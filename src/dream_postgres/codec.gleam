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
////   ids: List(Int),
////   connection: Connection,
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
  type Origin, type ReadIssue, NotSameType, OptionOrigin, coerce, format,
  get_decoder, get_encoder, get_gleam_type, get_type_validator, name, new, read,
  text_reading, tid_codec, timestamp_codec, wrapped_reading,
}
import dream_postgres/internal/codec/hstore
import dream_postgres/internal/codec/range as range_codecs
import dream_postgres/internal/codec/value_reading.{
  type DecodeIssue, Malformed, parse_utf8_text,
}
import dream_postgres/internal/driver/message.{BinaryFormat, TextFormat}
import dream_postgres/internal/query/definition.{type Value, get_value_of}
import dream_postgres/range.{type Range}
import dream_postgres/raw.{
  type Cell, type TypeDescription, Array, Base, Binary, Composite, Domain, Enum,
  Multirange, Null, Pseudo, Range, Text,
}
import gleam/bit_array.{from_string}
import gleam/dict.{type Dict}
import gleam/dynamic.{type Dynamic}
import gleam/list.{find, sort}
import gleam/option.{type Option, None, Some}
import gleam/result.{map_error, try}
import gleam/string.{compare}

/// A codec of the Gleam type `a`: it writes `a` as a PostgreSQL value, and
/// reads it back.
pub opaque type Codec(a) {
  Codec(hidden: codec_type.Codec(a))
}

// --- Standard codecs ----------------------------------------------------------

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

/// `xml`, as its text. The codec sends the text as UTF-8, so an encoding
/// declaration in the text must name UTF-8 or be left out.
pub const xml = Codec(hidden: codec_type.xml)

/// `jsonpath`, as the text of the path, for example `$.items[*].price`.
pub const json_path = Codec(hidden: codec_type.json_path)

/// `bytea`, as `BitArray`.
pub const bytea = Codec(hidden: codec_type.bytea)

/// `money`, as `Int`: the amount in the smallest unit of the currency, for
/// example `1250` for `$12.50`. The setting `lc_monetary` of the server
/// gives the number of fraction digits.
pub const money = Codec(hidden: codec_type.money)

/// `pg_lsn`, a position in the write-ahead log, as `Int`. The text
/// `16/B374D848` is the number `0x16B374D848`.
pub const log_sequence_number = Codec(hidden: codec_type.log_sequence_number)

/// `xid8`, a 64-bit transaction identifier, as `Int`.
pub const transaction_id = Codec(hidden: codec_type.transaction_id)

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
pub const timestamp = Codec(hidden: timestamp_codec)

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
pub const tid = Codec(hidden: tid_codec)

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

/// `tsvector`, as a list of lexemes.
pub const text_search_vector = Codec(hidden: codec_type.text_search_vector)

/// `tsquery`, as a `TsQuery`.
pub const text_search_query = Codec(hidden: codec_type.text_search_query)

/// The ltree type `ltree`, as the text of the label path, for example
/// `top.science.physics`.
pub const label_path = Codec(hidden: codec_type.label_path)

/// The ltree type `lquery`, a pattern that matches label paths, as its
/// text, for example `top.*`.
pub const label_path_query = Codec(hidden: codec_type.label_path_query)

/// The ltree type `ltxtquery`, a full-text pattern that matches label
/// paths, as its text, for example `science & !physics`.
pub const label_path_text_query = Codec(hidden: codec_type.label_path_text_query)

/// The pgvector type `vector`, as a `Vector`.
pub const vector = Codec(hidden: codec_type.vector)

/// The pgvector type `halfvec`, as a `HalfVector`.
pub const half_vector = Codec(hidden: codec_type.half_vector)

/// The pgvector type `sparsevec`, as a `SparseVector`.
pub const sparse_vector = Codec(hidden: codec_type.sparse_vector)

/// A field of a composite value, with its codec, for the `write` function
/// of `composite`.
pub opaque type Field {
  Field(hidden: Value)
}

/// What a standard codec reads, for a code generator: the PostgreSQL types
/// it accepts, the Gleam type it gives, the code that names it, and the
/// import lines that the code and the type need.
pub type CodecMapping {
  /// Supplies a generator with a codec expression, its type and the required imports.
  CodecMapping(
    postgres_types: List(String),
    gleam_type: String,
    code: String,
    imports: List(String),
  )
}

/// Gets the name of a codec, such as `int` or `nullable text`.
///
/// Returns the name that errors such as `ParameterTypeMismatch` use for the
/// codec.
///
/// ### Name an optional text codec <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/codec_name_label.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/codec.{get_codec_name, nullable, text}
///
/// /// The name of an optional text codec, as errors name it.
/// pub fn get_optional_text_name() -> String {
///   get_codec_name(nullable(text))
/// }
/// ```
pub fn get_codec_name(codec: Codec(a)) -> String {
  name(codec.hidden)
}

/// The hidden codec inside the codec, for the modules of this package.
@internal
pub fn codec_to_hidden(codec: Codec(a)) -> codec_type.Codec(a) {
  codec.hidden
}

/// The codec of a hidden codec, for the modules of this package.
@internal
pub fn hidden_to_codec(hidden: codec_type.Codec(a)) -> Codec(a) {
  Codec(hidden:)
}

/// A value of the codec's type, for a query that is built only to be
/// checked, such as a query of `boot_check.query_check`. A check uses the
/// codec of a parameter, never its value.
///
/// ### Make the checks of the queries of a module <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/user_checks.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/boot_check.{type QueryCheck, command_check, query_check}
/// import dream_postgres/codec.{get_codec_placeholder, int, text}
/// import dream_postgres/query.{named, parameter, query}
/// import dream_postgres/row.{column, row}
///
/// /// The checks of the queries of the user module. A check uses the codec of
/// /// each parameter, not its value, so each value is a placeholder.
/// pub fn queries() -> List(QueryCheck) {
///   [
///     query("SELECT id, email FROM users WHERE id = $1")
///       |> named("user.find")
///       |> parameter(int, get_codec_placeholder(int))
///       |> query_check({
///         use id <- column(int)
///         use email <- column(text)
///         row(#(id, email))
///       }),
///     query("DELETE FROM users WHERE id = $1")
///       |> named("user.delete")
///       |> parameter(int, get_codec_placeholder(int))
///       |> command_check,
///   ]
/// }
/// ```
pub fn get_codec_placeholder(codec: Codec(a)) -> a {
  codec_type.placeholder(codec.hidden)
}

// --- Combinators -------------------------------------------------------------

/// A codec that also takes NULL, as `None`.
///
/// ### Name an optional text codec <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/codec_name_label.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/codec.{get_codec_name, nullable, text}
///
/// /// The name of an optional text codec, as errors name it.
/// pub fn get_optional_text_name() -> String {
///   get_codec_name(nullable(text))
/// }
/// ```
pub fn nullable(inner: Codec(a)) -> Codec(Option(a)) {
  let hidden_inner = inner.hidden
  let inner_encode = get_encoder(hidden_inner)
  let inner_decode = get_decoder(hidden_inner)
  new(
    name: "nullable " <> name(hidden_inner),
    gleam_type: "Option(" <> get_gleam_type(hidden_inner) <> ")",
    format: format(hidden_inner),
    accepts: get_type_validator(hidden_inner),
    encode: fn(value, description, lookup) {
      serialize_optional(value, description, lookup, inner_encode)
    },
    decode: fn(value, description, lookup) {
      deserialize_optional(value, description, lookup, inner_decode)
    },
    placeholder: None,
    reading: wrapped_reading(hidden_inner, OptionOrigin, fn(content, origin) {
      parse_option(hidden_inner, content, origin)
    }),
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
  let labels = list.map(values, get_enum_text)
  new(
    name: "enum " <> type_name,
    gleam_type: type_name,
    format: BinaryFormat,
    accepts: fn(description, _lookup) {
      is_enum_accepted(description, type_name, labels)
    },
    encode: fn(value, _description, _lookup) {
      serialize_enum_label(values, value, type_name)
    },
    decode: fn(value, _description, _lookup) { deserialize_enum(value, values) },
    placeholder: first.0,
    reading: text_reading(
      find_enum_label(values, _, type_name),
      parse_enum_label(values, _),
    ),
  )
  |> Codec
}

/// A codec of a type that Dream Postgres has no codec for, such as an
/// extension's type. It also gives a type a Gleam type of your own. It
/// reads and writes the type's text form. This example reads an `ltree`
/// path as its labels, where `label_path` gives the text.
///
/// ### A codec of the ltree extension <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/ltree_codec.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/codec.{type Codec, custom}
/// import gleam/list.{contains}
/// import gleam/string.{join, split}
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
///   join(path.labels, ".")
/// }
///
/// fn path_from_string(text: String) -> Result(Path, String) {
///   let labels = split(text, ".")
///   case contains(labels, "") {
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
    accepts: fn(description, _lookup) { is_named_type(description, type_name) },
    encode: fn(value, _description, _lookup) {
      serialize_custom(value, to_text)
    },
    decode: fn(value, _description, _lookup) {
      deserialize_custom(value, from_text)
    },
    placeholder:,
    reading: text_reading(create_custom_text(to_text, _), from_text),
  )
  |> Codec
}

/// The extension type `hstore`, as a `Dict` of keys to values that can be
/// NULL. A function, because a constant cannot hold a `Dict`.
///
/// ### Format extension and multirange codec names <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/codec_labels.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/codec.{get_codec_name, hstore, int, multirange}
///
/// /// Format extension and multirange codec names.
/// pub fn format_codec_labels() -> #(String, String) {
///   #(get_codec_name(hstore()), get_codec_name(multirange(int)))
/// }
/// ```
pub fn hstore() -> Codec(Dict(String, Option(String))) {
  hstore.hstore()
  |> Codec
}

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
///
/// ### Format extension and multirange codec names <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/codec_labels.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/codec.{get_codec_name, hstore, int, multirange}
///
/// /// Format extension and multirange codec names.
/// pub fn format_codec_labels() -> #(String, String) {
///   #(get_codec_name(hstore()), get_codec_name(multirange(int)))
/// }
/// ```
pub fn multirange(element: Codec(a)) -> Codec(List(Range(a))) {
  element.hidden
  |> range_codecs.multirange
  |> Codec
}

/// The hidden value inside the field, for the modules of this package.
@internal
pub fn field_to_hidden(field: Field) -> Value {
  field.hidden
}

/// The field of a hidden value, for the modules of this package.
@internal
pub fn hidden_to_field(hidden: Value) -> Field {
  Field(hidden:)
}

/// A field of a composite value: its codec and its value. The fields go in
/// the order of the type's fields. `row.composite` writes a value as its
/// fields.
///
/// ### Answer a query with rows <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/answer_with_two_posts.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/codec.{field, int, text}
/// import dream_postgres/interceptor.{type Outcome, type Request, column, rows}
/// import gleam/option.{None, Some}
///
/// pub fn answer_with_two_posts(
///   request: Request,
///   next: fn(Request) -> Outcome,
/// ) -> Outcome {
///   case request.name {
///     Some("post.list") ->
///       rows([column("id", "int4"), column("title", "text")], [
///         [field(int, 1), field(text, "First")],
///         [field(int, 2), field(text, "Second")],
///       ])
///     Some(_) | None -> next(request)
///   }
/// }
/// ```
pub fn field(codec: Codec(a), value: a) -> Field {
  get_value_of(codec.hidden, value)
  |> Field
}

/// The fields of a value, as the hidden values that hidden code writes,
/// for the modules of this package.
@internal
pub fn serialize_hidden_fields(
  value: a,
  to_fields: fn(a) -> List(Field),
) -> List(Value) {
  value
  |> to_fields
  |> list.map(field_to_hidden)
}

/// Each standard codec, as a code generator writes it. A type that two
/// codecs accept, such as `date`, has its finite codec first. The codecs
/// that take another codec, such as `nullable`, `array` and `range`, are
/// not in the list: a generator writes them around these.
///
/// ### Find the codec of a column type <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/codec_for_type.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/codec.{type CodecMapping, standard_codecs}
/// import gleam/list.{contains, find}
///
/// /// The first standard codec that reads `type_name`, for example the
/// /// mapping of `codec.int` for `int4`.
/// pub fn codec_for_type(type_name: String) -> Result(CodecMapping, Nil) {
///   standard_codecs()
///   |> find(accepts(_, type_name))
/// }
///
/// fn accepts(mapping: CodecMapping, type_name: String) -> Bool {
///   contains(mapping.postgres_types, type_name)
/// }
/// ```
pub fn standard_codecs() -> List(CodecMapping) {
  [
    mapping(int, ["int2", "int4", "int8", "oid"], "int", [
      "dream_postgres/codec.{int}",
    ]),
    mapping(float, ["float4", "float8"], "float", [
      "dream_postgres/codec.{float}",
    ]),
    mapping(bool, ["bool"], "bool", ["dream_postgres/codec.{bool}"]),
    mapping(
      text,
      ["text", "varchar", "bpchar", "char", "name", "citext"],
      "text",
      ["dream_postgres/codec.{text}"],
    ),
    mapping(xml, ["xml"], "xml", ["dream_postgres/codec.{xml}"]),
    mapping(json_path, ["jsonpath"], "json_path", [
      "dream_postgres/codec.{json_path}",
    ]),
    mapping(bytea, ["bytea"], "bytea", ["dream_postgres/codec.{bytea}"]),
    mapping(money, ["money"], "money", ["dream_postgres/codec.{money}"]),
    mapping(log_sequence_number, ["pg_lsn"], "log_sequence_number", [
      "dream_postgres/codec.{log_sequence_number}",
    ]),
    mapping(transaction_id, ["xid8"], "transaction_id", [
      "dream_postgres/codec.{transaction_id}",
    ]),
    mapping(uuid, ["uuid"], "uuid", [
      "dream_postgres/codec.{uuid}",
      "dream_uuid.{type Uuid}",
    ]),
    mapping(numeric, ["numeric"], "numeric", ["dream_postgres/codec.{numeric}"]),
    mapping(json, ["json"], "json", [
      "dream_postgres/codec.{json}",
      "dream_postgres/json.{type Json}",
    ]),
    mapping(jsonb, ["jsonb"], "jsonb", [
      "dream_postgres/codec.{jsonb}",
      "dream_postgres/json.{type Json}",
    ]),
    mapping(date, ["date"], "date", [
      "dream_postgres/codec.{date}",
      "gleam/time/calendar.{type Date}",
    ]),
    mapping(date_or_infinite, ["date"], "date_or_infinite", [
      "dream_postgres/codec.{date_or_infinite}",
      "dream_postgres/time.{type MaybeInfinite}",
      "gleam/time/calendar.{type Date}",
    ]),
    mapping(time, ["time"], "time", [
      "dream_postgres/codec.{time}",
      "gleam/time/calendar.{type TimeOfDay}",
    ]),
    mapping(time_with_offset, ["timetz"], "time_with_offset", [
      "dream_postgres/codec.{time_with_offset}",
      "dream_postgres/time.{type TimeWithOffset}",
    ]),
    mapping(timestamp, ["timestamp"], "timestamp", [
      "dream_postgres/codec.{timestamp}",
      "gleam/time/timestamp.{type Timestamp}",
    ]),
    mapping(timestamp_or_infinite, ["timestamp"], "timestamp_or_infinite", [
      "dream_postgres/codec.{timestamp_or_infinite}",
      "dream_postgres/time.{type MaybeInfinite}",
      "gleam/time/timestamp.{type Timestamp}",
    ]),
    mapping(
      timestamp_with_time_zone,
      ["timestamptz"],
      "timestamp_with_time_zone",
      [
        "dream_postgres/codec.{timestamp_with_time_zone}",
        "gleam/time/timestamp.{type Timestamp}",
      ],
    ),
    mapping(
      timestamp_with_time_zone_or_infinite,
      ["timestamptz"],
      "timestamp_with_time_zone_or_infinite",
      [
        "dream_postgres/codec.{timestamp_with_time_zone_or_infinite}",
        "dream_postgres/time.{type MaybeInfinite}",
        "gleam/time/timestamp.{type Timestamp}",
      ],
    ),
    mapping(interval, ["interval"], "interval", [
      "dream_postgres/codec.{interval}",
      "dream_postgres/time.{type Interval}",
    ]),
    mapping(interval_or_infinite, ["interval"], "interval_or_infinite", [
      "dream_postgres/codec.{interval_or_infinite}",
      "dream_postgres/time.{type Interval, type MaybeInfinite}",
    ]),
    mapping(ip_network, ["inet", "cidr"], "ip_network", [
      "dream_postgres/codec.{ip_network}",
      "dream_postgres/network.{type IpNetwork}",
    ]),
    mapping(mac_address, ["macaddr", "macaddr8"], "mac_address", [
      "dream_postgres/codec.{mac_address}",
      "dream_postgres/network.{type MacAddress}",
    ]),
    mapping(bit_string, ["bit", "varbit"], "bit_string", [
      "dream_postgres/codec.{bit_string}",
    ]),
    mapping(tid, ["tid"], "tid", [
      "dream_postgres/codec.{tid}",
      "dream_postgres/tid.{type Tid}",
    ]),
    mapping(hstore(), ["hstore"], "hstore()", [
      "dream_postgres/codec.{hstore}",
      "gleam/dict.{type Dict}",
      "gleam/option.{type Option}",
    ]),
    mapping(point, ["point"], "point", [
      "dream_postgres/codec.{point}",
      "dream_postgres/geometry.{type Point}",
    ]),
    mapping(line, ["line"], "line", [
      "dream_postgres/codec.{line}",
      "dream_postgres/geometry.{type Line}",
    ]),
    mapping(line_segment, ["lseg"], "line_segment", [
      "dream_postgres/codec.{line_segment}",
      "dream_postgres/geometry.{type LineSegment}",
    ]),
    mapping(box, ["box"], "box", [
      "dream_postgres/codec.{box}",
      "dream_postgres/geometry.{type Box}",
    ]),
    mapping(path, ["path"], "path", [
      "dream_postgres/codec.{path}",
      "dream_postgres/geometry.{type Path}",
    ]),
    mapping(polygon, ["polygon"], "polygon", [
      "dream_postgres/codec.{polygon}",
      "dream_postgres/geometry.{type Polygon}",
    ]),
    mapping(circle, ["circle"], "circle", [
      "dream_postgres/codec.{circle}",
      "dream_postgres/geometry.{type Circle}",
    ]),
    mapping(text_search_vector, ["tsvector"], "text_search_vector", [
      "dream_postgres/codec.{text_search_vector}",
      "dream_postgres/text_search.{type TsVector}",
    ]),
    mapping(text_search_query, ["tsquery"], "text_search_query", [
      "dream_postgres/codec.{text_search_query}",
      "dream_postgres/text_search.{type TsQuery}",
    ]),
    mapping(label_path, ["ltree"], "label_path", [
      "dream_postgres/codec.{label_path}",
    ]),
    mapping(label_path_query, ["lquery"], "label_path_query", [
      "dream_postgres/codec.{label_path_query}",
    ]),
    mapping(label_path_text_query, ["ltxtquery"], "label_path_text_query", [
      "dream_postgres/codec.{label_path_text_query}",
    ]),
    mapping(vector, ["vector"], "vector", [
      "dream_postgres/codec.{vector}",
      "dream_postgres/vector.{type Vector}",
    ]),
    mapping(half_vector, ["halfvec"], "half_vector", [
      "dream_postgres/codec.{half_vector}",
      "dream_postgres/vector.{type HalfVector}",
    ]),
    mapping(sparse_vector, ["sparsevec"], "sparse_vector", [
      "dream_postgres/codec.{sparse_vector}",
      "dream_postgres/vector.{type SparseVector}",
    ]),
  ]
}

fn parse_option(
  inner: codec_type.Codec(a),
  content: Dynamic,
  origin: Origin,
) -> Result(Option(a), ReadIssue) {
  case origin {
    OptionOrigin(inner: inner_origin) ->
      parse_present(inner, coerce(content), inner_origin)
    _ -> Error(NotSameType)
  }
}

fn parse_present(
  inner: codec_type.Codec(a),
  value: Option(Dynamic),
  origin: Origin,
) -> Result(Option(a), ReadIssue) {
  case value {
    Some(present) -> read(inner, present, origin) |> result.map(Some)
    None -> Ok(None)
  }
}

fn is_enum_accepted(
  description: TypeDescription,
  type_name: String,
  labels: List(String),
) -> Bool {
  case description.kind {
    Enum(labels: database_labels) ->
      description.name == type_name
      && sort(database_labels, compare) == sort(labels, compare)
    Base
    | Composite(..)
    | Domain(..)
    | Range(..)
    | Multirange(..)
    | Array(..)
    | Pseudo -> False
  }
}

fn serialize_enum_label(
  values: List(#(a, String)),
  value: a,
  type_name: String,
) -> Result(Cell, String) {
  find_enum_label(values, value, type_name)
  |> result.map(serialize_label)
}

fn find_enum_label(
  values: List(#(a, String)),
  value: a,
  type_name: String,
) -> Result(String, String) {
  case find(values, has_value(_, value)) {
    Ok(#(_, label)) -> Ok(label)
    Error(Nil) -> Error("the value is not one of the labels of " <> type_name)
  }
}

fn deserialize_enum_label(
  values: List(#(a, String)),
  label: String,
) -> Result(a, DecodeIssue) {
  parse_enum_label(values, label) |> map_error(Malformed)
}

fn parse_enum_label(
  values: List(#(a, String)),
  label: String,
) -> Result(a, String) {
  case find(values, has_label(_, label)) {
    Ok(#(found, _)) -> Ok(found)
    Error(Nil) -> Error("the label " <> label <> " is not a label of the codec")
  }
}

fn create_custom_text(
  to_text: fn(a) -> String,
  value: a,
) -> Result(String, String) {
  Ok(to_text(value))
}

fn mapping(
  codec: Codec(a),
  postgres_types: List(String),
  code: String,
  imports: List(String),
) -> CodecMapping {
  CodecMapping(
    postgres_types:,
    gleam_type: get_gleam_type(codec.hidden),
    code:,
    imports:,
  )
}

fn serialize_optional(value, description, lookup, inner_encode) {
  case value {
    Some(present) -> inner_encode(present, description, lookup)
    None -> Ok(Null)
  }
}

fn deserialize_optional(value, description, lookup, inner_decode) {
  case value {
    Null -> Ok(None)
    Binary(..) | Text(..) ->
      inner_decode(value, description, lookup) |> result.map(Some)
  }
}

fn get_enum_text(pair: #(a, String)) {
  pair.1
}

fn deserialize_enum(value, values) {
  use label <- try(parse_utf8_text(value))
  deserialize_enum_label(values, label)
}

fn is_named_type(description: TypeDescription, type_name) -> Bool {
  description.name == type_name
}

fn serialize_custom(value, to_text) {
  Ok(Text(from_string(to_text(value))))
}

fn deserialize_custom(value, from_text) {
  use text <- try(parse_utf8_text(value))
  from_text(text) |> map_error(Malformed)
}

fn serialize_label(label) {
  Binary(from_string(label))
}

fn has_value(pair: #(a, String), value) -> Bool {
  pair.0 == value
}

fn has_label(pair: #(a, String), label) -> Bool {
  pair.1 == label
}
