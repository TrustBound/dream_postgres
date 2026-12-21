//// The codec type and its helpers, for the modules of Dream Postgres that
//// define codecs. An app uses `dream_postgres/codec` and never this module.
////
//// The type is opaque: the rest of the package builds a codec with `new`,
//// and reads its parts with the functions of this module. The built-in
//// codecs are constants here, because only this module can build a
//// constant of the type. Each family module holds the functions that a
//// built-in codec of its family points at.

import dream_postgres/geometry.{
  Box, Circle, Line, LineSegment, Path, Point, Polygon,
} as _
import dream_postgres/internal/codec/bit_string.{
  accepts_bit_string, decode_bit_string, encode_bit_string,
}
import dream_postgres/internal/codec/geometry.{
  accepts_box, accepts_circle, accepts_line, accepts_line_segment, accepts_path,
  accepts_point, accepts_polygon, decode_box, decode_circle, decode_line,
  decode_line_segment, decode_path, decode_point, decode_polygon, encode_box,
  encode_circle, encode_line, encode_line_segment, encode_path, encode_point,
  encode_polygon,
} as _
import dream_postgres/internal/codec/json.{
  accepts_json, accepts_jsonb, decode_json, decode_jsonb, encode_json,
  encode_jsonb,
} as _
import dream_postgres/internal/codec/network.{
  accepts_ip_network, accepts_mac_address, decode_ip_network, decode_mac_address,
  encode_ip_network, encode_mac_address,
} as _
import dream_postgres/internal/codec/numeric.{
  accepts_numeric, decode_numeric, encode_numeric,
}
import dream_postgres/internal/codec/scalar.{
  accepts_bool, accepts_bytea, accepts_float, accepts_int,
  accepts_log_sequence_number, accepts_money, accepts_text,
  accepts_transaction_id, accepts_uuid, accepts_xml, decode_bool, decode_bytea,
  decode_float, decode_int, decode_money, decode_text, decode_unsigned_int8,
  decode_uuid, encode_bool, encode_bytea, encode_float, encode_int, encode_money,
  encode_text, encode_unsigned_int8, encode_uuid,
}
import dream_postgres/internal/codec/text_search.{
  accepts_text_search_query, accepts_text_search_vector,
  decode_text_search_query, decode_text_search_vector, encode_text_search_query,
  encode_text_search_vector,
} as _
import dream_postgres/internal/codec/tid.{accepts_tid, decode_tid, encode_tid} as _
import dream_postgres/internal/codec/time.{
  accepts_date, accepts_interval, accepts_time, accepts_time_with_offset,
  accepts_timestamp, accepts_timestamp_with_time_zone, decode_date,
  decode_infinite_date, decode_infinite_interval, decode_infinite_timestamp,
  decode_interval, decode_time, decode_time_with_offset, decode_timestamp,
  encode_date, encode_infinite_date, encode_infinite_interval,
  encode_infinite_timestamp, encode_interval, encode_time,
  encode_time_with_offset, encode_timestamp,
} as _
import dream_postgres/internal/codec/value_reading.{
  type DecodeIssue, type TypeLookup,
}
import dream_postgres/internal/codec/vector.{
  accepts_half_vector, accepts_sparse_vector, accepts_vector, decode_half_vector,
  decode_sparse_vector, decode_vector, encode_half_vector, encode_sparse_vector,
  encode_vector,
} as _
import dream_postgres/internal/codec/versioned_text.{
  accepts_json_path, accepts_label_path, accepts_label_path_query,
  accepts_label_path_text_query, decode_versioned_text, encode_versioned_text,
}
import dream_postgres/internal/driver/message.{type Format, BinaryFormat}
import dream_postgres/json.{null} as _
import dream_postgres/network.{IpNetwork, Ipv4, placeholder_mac_address} as _
import dream_postgres/raw.{
  type Cell, type TypeDescription, Array, Base, Composite, Domain, Enum,
  Multirange, Pseudo, Range,
}
import dream_postgres/text_search.{EmptyQuery} as _
import dream_postgres/tid.{Tid} as _
import dream_postgres/time.{Interval, PositiveInfinity, TimeWithOffset} as _
import dream_postgres/vector.{
  placeholder_half_vector, placeholder_sparse_vector, placeholder_vector,
} as _
import dream_uuid.{nil}
import gleam/dynamic.{type Dynamic}
import gleam/result.{map_error, try}
import gleam/time/calendar.{Date, January, TimeOfDay}
import gleam/time/timestamp.{unix_epoch}

/// A codec of the Gleam type `a`.
pub opaque type Codec(a) {
  Codec(
    /// The codec's name in error messages, for example `int` or
    /// `array of text`.
    name: String,
    /// The Gleam type, as code, for example `Int` or `List(String)`.
    gleam_type: String,
    /// The format, binary or text, that the codec reads and writes.
    format: Format,
    /// Whether the codec takes a type. Domains are resolved before.
    accepts: fn(TypeDescription, TypeLookup) -> Bool,
    /// Writes a value for a parameter of the given type.
    encode: fn(a, TypeDescription, TypeLookup) -> Result(Cell, String),
    /// Reads a cell of a column of the given type.
    decode: fn(Cell, TypeDescription, TypeLookup) -> Result(a, DecodeIssue),
    /// A value of the type, for the pass that lists a row reader's codecs.
    placeholder: a,
    /// How `read_parameter` reads a value of this codec from a field.
    reading: Reading(a),
  )
}

/// How a codec reads the value of a field, for `read_parameter`.
pub type Reading(a) {
  /// A built-in codec, or `nullable`, `array`, `range` or `multirange` of
  /// built-in codecs. Only this package makes one, so the codec's
  /// `gleam_type` names its Gleam type exactly: a value of a codec of the
  /// same `gleam_type` is a value of this type.
  ReadByType
  /// A codec with a part that a user made, such as `enum`, `custom`,
  /// `composite`, or `array` of them. It reads a value through its origin.
  ReadByParts(origin: Origin, read: fn(Dynamic, Origin) -> Result(a, ReadIssue))
}

/// What a field's value is, as the codec that wrote it tells a reader.
pub type Origin {
  /// A value of a built-in codec, of the Gleam type `gleam_type`.
  TypedOrigin(gleam_type: String)
  /// A value of `custom` or `enum`, which writes it as its text form.
  TextOrigin(to_text: fn(Dynamic) -> Result(String, String))
  /// An `Option` of values of the inner origin.
  OptionOrigin(inner: Origin)
  /// A `List` of values of the element origin.
  ListOrigin(element: Origin)
  /// A `Range` of values of the element origin.
  RangeOrigin(element: Origin)
  /// A composite value of the type `type_name`, as the parts that its
  /// `write` function gives, each with its own origin.
  FieldsOrigin(
    type_name: String,
    parts: fn(Dynamic) -> List(#(Dynamic, Origin)),
  )
}

/// Why a codec could not read a field's value.
pub type ReadIssue {
  /// The field is a secret parameter.
  SecretValue
  /// The field's value is not of the codec's type.
  NotSameType
  /// The field's text form could not be written, or the codec could not
  /// parse it.
  UnreadableText(reason: String)
  /// A composite codec's reader reads a part by name, and the parts of a
  /// composite parameter have no names before the server describes them.
  NamedPart(name: String)
}

/// The origin of the values that the codec writes.
pub fn origin(codec: Codec(a)) -> Origin {
  case codec.reading {
    ReadByType -> TypedOrigin(gleam_type: codec.gleam_type)
    ReadByParts(origin:, ..) -> origin
  }
}

/// Reads a field's value, of the given origin, as the codec's type.
pub fn read(
  codec: Codec(a),
  content: Dynamic,
  origin: Origin,
) -> Result(a, ReadIssue) {
  case codec.reading, origin {
    ReadByType, TypedOrigin(gleam_type:) if gleam_type == codec.gleam_type ->
      Ok(coerce(content))
    ReadByType, _ -> Error(NotSameType)
    ReadByParts(read: read_parts, ..), _ -> read_parts(content, origin)
  }
}

/// The reading of a codec, such as `nullable` or `array`, whose values hold
/// values of the element codec. It reads by type when the element codec
/// does. Otherwise it reads through `read_parts`, with the origin that
/// `wrap` makes of the element codec's origin.
pub fn wrapped_reading(
  element: Codec(e),
  wrap: fn(Origin) -> Origin,
  read_parts: fn(Dynamic, Origin) -> Result(a, ReadIssue),
) -> Reading(a) {
  case element.reading {
    ReadByType -> ReadByType
    ReadByParts(origin: element_origin, ..) ->
      ReadByParts(origin: wrap(element_origin), read: read_parts)
  }
}

/// The reading of a codec, such as `custom` or `enum`, that reads and
/// writes its values as text. A field of such a codec is read through its
/// text form: the field's codec writes the text, and `parse` reads it.
pub fn text_reading(
  to_text: fn(a) -> Result(String, String),
  parse: fn(String) -> Result(a, String),
) -> Reading(a) {
  ReadByParts(
    origin: TextOrigin(to_text: write_dynamic_text(to_text, _)),
    read: fn(content, origin) { read_through_text(content, origin, parse) },
  )
}

fn write_dynamic_text(
  to_text: fn(a) -> Result(String, String),
  content: Dynamic,
) -> Result(String, String) {
  to_text(coerce(content))
}

fn read_through_text(
  content: Dynamic,
  origin: Origin,
  parse: fn(String) -> Result(a, String),
) -> Result(a, ReadIssue) {
  case origin {
    TextOrigin(to_text:) ->
      to_text(content)
      |> try(parse)
      |> map_error(UnreadableText)
    TypedOrigin(..)
    | OptionOrigin(..)
    | ListOrigin(..)
    | RangeOrigin(..)
    | FieldsOrigin(..) -> Error(NotSameType)
  }
}

/// A value as `Dynamic`, or `Dynamic` as the type that its origin proves.
/// Erlang values carry no static type, so this is the identity.
@external(erlang, "gleam_stdlib", "identity")
pub fn coerce(value: a) -> b

/// A codec from its parts. The built-in constants and the functions that
/// make a codec, such as `nullable` and `array`, use it.
pub fn new(
  name name: String,
  gleam_type gleam_type: String,
  format format: Format,
  accepts accepts: fn(TypeDescription, TypeLookup) -> Bool,
  encode encode: fn(a, TypeDescription, TypeLookup) -> Result(Cell, String),
  decode decode: fn(Cell, TypeDescription, TypeLookup) -> Result(a, DecodeIssue),
  placeholder placeholder: a,
  reading reading: Reading(a),
) -> Codec(a) {
  Codec(
    name:,
    gleam_type:,
    format:,
    accepts:,
    encode:,
    decode:,
    placeholder:,
    reading:,
  )
}

/// The function of the codec that checks a type, with no domain resolved.
pub fn accepts_function(
  codec: Codec(a),
) -> fn(TypeDescription, TypeLookup) -> Bool {
  codec.accepts
}

/// The function of the codec that writes a value, with no domain resolved.
pub fn encode_function(
  codec: Codec(a),
) -> fn(a, TypeDescription, TypeLookup) -> Result(Cell, String) {
  codec.encode
}

/// The function of the codec that reads a cell, with no domain resolved.
pub fn decode_function(
  codec: Codec(a),
) -> fn(Cell, TypeDescription, TypeLookup) -> Result(a, DecodeIssue) {
  codec.decode
}

// --- Internal access for the rest of the package ----------------------------

/// The codec's name in error messages.
pub fn name(codec: Codec(a)) -> String {
  codec.name
}

/// The Gleam type of the codec, as code.
pub fn gleam_type(codec: Codec(a)) -> String {
  codec.gleam_type
}

/// The format, binary or text, of the codec.
pub fn format(codec: Codec(a)) -> Format {
  codec.format
}

/// The placeholder value of the codec.
pub fn placeholder(codec: Codec(a)) -> a {
  codec.placeholder
}

/// Whether the codec takes a type, after its domains are resolved.
pub fn accepts(
  codec: Codec(a),
  description: TypeDescription,
  lookup: TypeLookup,
) -> Bool {
  codec.accepts(resolve_domain(description, lookup), lookup)
}

/// Writes a value for a parameter of a type.
pub fn encode(
  codec: Codec(a),
  value: a,
  description: TypeDescription,
  lookup: TypeLookup,
) -> Result(Cell, String) {
  codec.encode(value, resolve_domain(description, lookup), lookup)
}

/// Reads a cell of a column of a type.
pub fn decode(
  codec: Codec(a),
  value: Cell,
  description: TypeDescription,
  lookup: TypeLookup,
) -> Result(a, DecodeIssue) {
  codec.decode(value, resolve_domain(description, lookup), lookup)
}

fn resolve_domain_base(
  description: TypeDescription,
  base_type_id: Int,
  lookup: TypeLookup,
) -> TypeDescription {
  case lookup(base_type_id) {
    Ok(base) -> resolve_domain(base, lookup)
    Error(Nil) -> description
  }
}

// A domain reads and writes as its base type. A domain whose base cannot
// be found stays a domain, which no codec takes.
fn resolve_domain(
  description: TypeDescription,
  lookup: TypeLookup,
) -> TypeDescription {
  case description.kind {
    Domain(base_type_id:) ->
      resolve_domain_base(description, base_type_id, lookup)
    Base
    | Enum(..)
    | Composite(..)
    | Range(..)
    | Multirange(..)
    | Array(..)
    | Pseudo -> description
  }
}

// --- The built-in codecs ----------------------------------------------------

pub const bit_string =
  Codec(
    name: "bit string",
    gleam_type: "BitArray",
    format: BinaryFormat,
    accepts: accepts_bit_string,
    encode: encode_bit_string,
    decode: decode_bit_string,
    placeholder: <<>>,
    reading: ReadByType,
  )

pub const point =
  Codec(
    name: "point",
    gleam_type: "Point",
    format: BinaryFormat,
    accepts: accepts_point,
    encode: encode_point,
    decode: decode_point,
    placeholder: Point(0.0, 0.0),
    reading: ReadByType,
  )

pub const line =
  Codec(
    name: "line",
    gleam_type: "Line",
    format: BinaryFormat,
    accepts: accepts_line,
    encode: encode_line,
    decode: decode_line,
    placeholder: Line(0.0, 1.0, 0.0),
    reading: ReadByType,
  )

pub const line_segment =
  Codec(
    name: "line segment",
    gleam_type: "LineSegment",
    format: BinaryFormat,
    accepts: accepts_line_segment,
    encode: encode_line_segment,
    decode: decode_line_segment,
    placeholder: LineSegment(Point(0.0, 0.0), Point(0.0, 0.0)),
    reading: ReadByType,
  )

pub const box =
  Codec(
    name: "box",
    gleam_type: "Box",
    format: BinaryFormat,
    accepts: accepts_box,
    encode: encode_box,
    decode: decode_box,
    placeholder: Box(Point(0.0, 0.0), Point(0.0, 0.0)),
    reading: ReadByType,
  )

pub const path =
  Codec(
    name: "path",
    gleam_type: "Path",
    format: BinaryFormat,
    accepts: accepts_path,
    encode: encode_path,
    decode: decode_path,
    placeholder: Path(True, []),
    reading: ReadByType,
  )

pub const polygon =
  Codec(
    name: "polygon",
    gleam_type: "Polygon",
    format: BinaryFormat,
    accepts: accepts_polygon,
    encode: encode_polygon,
    decode: decode_polygon,
    placeholder: Polygon([]),
    reading: ReadByType,
  )

pub const circle =
  Codec(
    name: "circle",
    gleam_type: "Circle",
    format: BinaryFormat,
    accepts: accepts_circle,
    encode: encode_circle,
    decode: decode_circle,
    placeholder: Circle(Point(0.0, 0.0), 0.0),
    reading: ReadByType,
  )

pub const json =
  Codec(
    name: "json",
    gleam_type: "Json",
    format: BinaryFormat,
    accepts: accepts_json,
    encode: encode_json,
    decode: decode_json,
    placeholder: null,
    reading: ReadByType,
  )

pub const jsonb =
  Codec(
    name: "jsonb",
    gleam_type: "Json",
    format: BinaryFormat,
    accepts: accepts_jsonb,
    encode: encode_jsonb,
    decode: decode_jsonb,
    placeholder: null,
    reading: ReadByType,
  )

pub const ip_network =
  Codec(
    name: "ip network",
    gleam_type: "IpNetwork",
    format: BinaryFormat,
    accepts: accepts_ip_network,
    encode: encode_ip_network,
    decode: decode_ip_network,
    placeholder: IpNetwork(Ipv4(0, 0, 0, 0), 32),
    reading: ReadByType,
  )

pub const mac_address =
  Codec(
    name: "mac address",
    gleam_type: "MacAddress",
    format: BinaryFormat,
    accepts: accepts_mac_address,
    encode: encode_mac_address,
    decode: decode_mac_address,
    placeholder: placeholder_mac_address,
    reading: ReadByType,
  )

/// `numeric`, as its exact text, in the binary format.
pub const numeric =
  Codec(
    name: "numeric",
    gleam_type: "String",
    format: BinaryFormat,
    accepts: accepts_numeric,
    encode: encode_numeric,
    decode: decode_numeric,
    placeholder: "0",
    reading: ReadByType,
  )

pub const text_search_vector =
  Codec(
    name: "text search vector",
    gleam_type: "TsVector",
    format: BinaryFormat,
    accepts: accepts_text_search_vector,
    encode: encode_text_search_vector,
    decode: decode_text_search_vector,
    placeholder: [],
    reading: ReadByType,
  )

pub const text_search_query =
  Codec(
    name: "text search query",
    gleam_type: "TsQuery",
    format: BinaryFormat,
    accepts: accepts_text_search_query,
    encode: encode_text_search_query,
    decode: decode_text_search_query,
    placeholder: EmptyQuery,
    reading: ReadByType,
  )

pub const tid_codec =
  Codec(
    name: "tid",
    gleam_type: "Tid",
    format: BinaryFormat,
    accepts: accepts_tid,
    encode: encode_tid,
    decode: decode_tid,
    placeholder: Tid(0, 0),
    reading: ReadByType,
  )

pub const date =
  Codec(
    name: "date",
    gleam_type: "Date",
    format: BinaryFormat,
    accepts: accepts_date,
    encode: encode_date,
    decode: decode_date,
    placeholder: Date(2000, January, 1),
    reading: ReadByType,
  )

pub const date_or_infinite =
  Codec(
    name: "date or infinite",
    gleam_type: "MaybeInfinite(Date)",
    format: BinaryFormat,
    accepts: accepts_date,
    encode: encode_infinite_date,
    decode: decode_infinite_date,
    placeholder: PositiveInfinity,
    reading: ReadByType,
  )

pub const time =
  Codec(
    name: "time",
    gleam_type: "TimeOfDay",
    format: BinaryFormat,
    accepts: accepts_time,
    encode: encode_time,
    decode: decode_time,
    placeholder: TimeOfDay(0, 0, 0, 0),
    reading: ReadByType,
  )

pub const time_with_offset =
  Codec(
    name: "time with offset",
    gleam_type: "TimeWithOffset",
    format: BinaryFormat,
    accepts: accepts_time_with_offset,
    encode: encode_time_with_offset,
    decode: decode_time_with_offset,
    placeholder: TimeWithOffset(TimeOfDay(0, 0, 0, 0), 0),
    reading: ReadByType,
  )

pub const timestamp_codec =
  Codec(
    name: "timestamp",
    gleam_type: "Timestamp",
    format: BinaryFormat,
    accepts: accepts_timestamp,
    encode: encode_timestamp,
    decode: decode_timestamp,
    placeholder: unix_epoch,
    reading: ReadByType,
  )

pub const timestamp_or_infinite =
  Codec(
    name: "timestamp or infinite",
    gleam_type: "MaybeInfinite(Timestamp)",
    format: BinaryFormat,
    accepts: accepts_timestamp,
    encode: encode_infinite_timestamp,
    decode: decode_infinite_timestamp,
    placeholder: PositiveInfinity,
    reading: ReadByType,
  )

pub const timestamp_with_time_zone =
  Codec(
    name: "timestamp with time zone",
    gleam_type: "Timestamp",
    format: BinaryFormat,
    accepts: accepts_timestamp_with_time_zone,
    encode: encode_timestamp,
    decode: decode_timestamp,
    placeholder: unix_epoch,
    reading: ReadByType,
  )

pub const timestamp_with_time_zone_or_infinite =
  Codec(
    name: "timestamp with time zone or infinite",
    gleam_type: "MaybeInfinite(Timestamp)",
    format: BinaryFormat,
    accepts: accepts_timestamp_with_time_zone,
    encode: encode_infinite_timestamp,
    decode: decode_infinite_timestamp,
    placeholder: PositiveInfinity,
    reading: ReadByType,
  )

pub const interval =
  Codec(
    name: "interval",
    gleam_type: "Interval",
    format: BinaryFormat,
    accepts: accepts_interval,
    encode: encode_interval,
    decode: decode_interval,
    placeholder: Interval(0, 0, 0),
    reading: ReadByType,
  )

pub const interval_or_infinite =
  Codec(
    name: "interval or infinite",
    gleam_type: "MaybeInfinite(Interval)",
    format: BinaryFormat,
    accepts: accepts_interval,
    encode: encode_infinite_interval,
    decode: decode_infinite_interval,
    placeholder: PositiveInfinity,
    reading: ReadByType,
  )

pub const vector =
  Codec(
    name: "vector",
    gleam_type: "Vector",
    format: BinaryFormat,
    accepts: accepts_vector,
    encode: encode_vector,
    decode: decode_vector,
    placeholder: placeholder_vector,
    reading: ReadByType,
  )

pub const half_vector =
  Codec(
    name: "half vector",
    gleam_type: "HalfVector",
    format: BinaryFormat,
    accepts: accepts_half_vector,
    encode: encode_half_vector,
    decode: decode_half_vector,
    placeholder: placeholder_half_vector,
    reading: ReadByType,
  )

pub const sparse_vector =
  Codec(
    name: "sparse vector",
    gleam_type: "SparseVector",
    format: BinaryFormat,
    accepts: accepts_sparse_vector,
    encode: encode_sparse_vector,
    decode: decode_sparse_vector,
    placeholder: placeholder_sparse_vector,
    reading: ReadByType,
  )

pub const int =
  Codec(
    name: "int",
    gleam_type: "Int",
    format: BinaryFormat,
    accepts: accepts_int,
    encode: encode_int,
    decode: decode_int,
    placeholder: 0,
    reading: ReadByType,
  )

pub const float =
  Codec(
    name: "float",
    gleam_type: "Float",
    format: BinaryFormat,
    accepts: accepts_float,
    encode: encode_float,
    decode: decode_float,
    placeholder: 0.0,
    reading: ReadByType,
  )

pub const bool =
  Codec(
    name: "bool",
    gleam_type: "Bool",
    format: BinaryFormat,
    accepts: accepts_bool,
    encode: encode_bool,
    decode: decode_bool,
    placeholder: False,
    reading: ReadByType,
  )

pub const text =
  Codec(
    name: "text",
    gleam_type: "String",
    format: BinaryFormat,
    accepts: accepts_text,
    encode: encode_text,
    decode: decode_text,
    placeholder: "",
    reading: ReadByType,
  )

pub const bytea =
  Codec(
    name: "bytea",
    gleam_type: "BitArray",
    format: BinaryFormat,
    accepts: accepts_bytea,
    encode: encode_bytea,
    decode: decode_bytea,
    placeholder: <<>>,
    reading: ReadByType,
  )

pub const uuid =
  Codec(
    name: "uuid",
    gleam_type: "Uuid",
    format: BinaryFormat,
    accepts: accepts_uuid,
    encode: encode_uuid,
    decode: decode_uuid,
    placeholder: nil,
    reading: ReadByType,
  )

pub const money =
  Codec(
    name: "money",
    gleam_type: "Int",
    format: BinaryFormat,
    accepts: accepts_money,
    encode: encode_money,
    decode: decode_money,
    placeholder: 0,
    reading: ReadByType,
  )

pub const log_sequence_number =
  Codec(
    name: "log sequence number",
    gleam_type: "Int",
    format: BinaryFormat,
    accepts: accepts_log_sequence_number,
    encode: encode_unsigned_int8,
    decode: decode_unsigned_int8,
    placeholder: 0,
    reading: ReadByType,
  )

pub const transaction_id =
  Codec(
    name: "transaction id",
    gleam_type: "Int",
    format: BinaryFormat,
    accepts: accepts_transaction_id,
    encode: encode_unsigned_int8,
    decode: decode_unsigned_int8,
    placeholder: 0,
    reading: ReadByType,
  )

pub const xml =
  Codec(
    name: "xml",
    gleam_type: "String",
    format: BinaryFormat,
    accepts: accepts_xml,
    encode: encode_text,
    decode: decode_text,
    placeholder: "",
    reading: ReadByType,
  )

pub const json_path =
  Codec(
    name: "json path",
    gleam_type: "String",
    format: BinaryFormat,
    accepts: accepts_json_path,
    encode: encode_versioned_text,
    decode: decode_versioned_text,
    placeholder: "",
    reading: ReadByType,
  )

pub const label_path =
  Codec(
    name: "label path",
    gleam_type: "String",
    format: BinaryFormat,
    accepts: accepts_label_path,
    encode: encode_versioned_text,
    decode: decode_versioned_text,
    placeholder: "",
    reading: ReadByType,
  )

pub const label_path_query =
  Codec(
    name: "label path query",
    gleam_type: "String",
    format: BinaryFormat,
    accepts: accepts_label_path_query,
    encode: encode_versioned_text,
    decode: decode_versioned_text,
    placeholder: "",
    reading: ReadByType,
  )

pub const label_path_text_query =
  Codec(
    name: "label path text query",
    gleam_type: "String",
    format: BinaryFormat,
    accepts: accepts_label_path_text_query,
    encode: encode_versioned_text,
    decode: decode_versioned_text,
    placeholder: "",
    reading: ReadByType,
  )
