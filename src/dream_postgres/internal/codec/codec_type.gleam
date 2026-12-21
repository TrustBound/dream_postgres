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
  deserialize_bit_string, is_bit_string_accepted, serialize_bit_string,
}
import dream_postgres/internal/codec/geometry.{
  deserialize_box, deserialize_circle, deserialize_line,
  deserialize_line_segment, deserialize_path, deserialize_point,
  deserialize_polygon, is_box_accepted, is_circle_accepted, is_line_accepted,
  is_line_segment_accepted, is_path_accepted, is_point_accepted,
  is_polygon_accepted, serialize_box, serialize_circle, serialize_line,
  serialize_line_segment, serialize_path, serialize_point, serialize_polygon,
} as _
import dream_postgres/internal/codec/json.{
  deserialize_json, deserialize_jsonb, is_json_accepted, is_jsonb_accepted,
  serialize_json, serialize_jsonb,
} as _
import dream_postgres/internal/codec/network.{
  deserialize_ip_network, deserialize_mac_address, is_ip_network_accepted,
  is_mac_address_accepted, serialize_ip_network, serialize_mac_address,
} as _
import dream_postgres/internal/codec/numeric.{
  deserialize_numeric, is_numeric_accepted, serialize_numeric,
}
import dream_postgres/internal/codec/scalar.{
  deserialize_bool, deserialize_bytea, deserialize_float, deserialize_int,
  deserialize_money, deserialize_text, deserialize_unsigned_int8,
  deserialize_uuid, is_bool_accepted, is_bytea_accepted, is_float_accepted,
  is_int_accepted, is_log_sequence_number_accepted, is_money_accepted,
  is_text_accepted, is_transaction_id_accepted, is_uuid_accepted,
  is_xml_accepted, serialize_bool, serialize_bytea, serialize_float,
  serialize_int, serialize_money, serialize_text, serialize_unsigned_int8,
  serialize_uuid,
}
import dream_postgres/internal/codec/text_search.{
  deserialize_text_search_query, deserialize_text_search_vector,
  is_text_search_query_accepted, is_text_search_vector_accepted,
  serialize_text_search_query, serialize_text_search_vector,
} as _
import dream_postgres/internal/codec/tid.{
  deserialize_tid, is_tid_accepted, serialize_tid,
} as _
import dream_postgres/internal/codec/time.{
  deserialize_date, deserialize_infinite_date, deserialize_infinite_interval,
  deserialize_infinite_timestamp, deserialize_interval, deserialize_time,
  deserialize_time_with_offset, deserialize_timestamp, is_date_accepted,
  is_interval_accepted, is_time_accepted, is_time_with_offset_accepted,
  is_timestamp_accepted, is_timestamp_with_time_zone_accepted, serialize_date,
  serialize_infinite_date, serialize_infinite_interval,
  serialize_infinite_timestamp, serialize_interval, serialize_time,
  serialize_time_with_offset, serialize_timestamp,
} as _
import dream_postgres/internal/codec/value_reading.{
  type DecodeIssue, type TypeLookup,
}
import dream_postgres/internal/codec/vector.{
  deserialize_half_vector, deserialize_sparse_vector, deserialize_vector,
  is_half_vector_accepted, is_sparse_vector_accepted, is_vector_accepted,
  serialize_half_vector, serialize_sparse_vector, serialize_vector,
} as _
import dream_postgres/internal/codec/versioned_text.{
  deserialize_versioned_text, is_json_path_accepted, is_label_path_accepted,
  is_label_path_query_accepted, is_label_path_text_query_accepted,
  serialize_versioned_text,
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

// --- The built-in codecs ----------------------------------------------------

pub const bit_string =
  Codec(
    name: "bit string",
    gleam_type: "BitArray",
    format: BinaryFormat,
    accepts: is_bit_string_accepted,
    encode: serialize_bit_string,
    decode: deserialize_bit_string,
    placeholder: <<>>,
    reading: ReadByType,
  )

pub const point =
  Codec(
    name: "point",
    gleam_type: "Point",
    format: BinaryFormat,
    accepts: is_point_accepted,
    encode: serialize_point,
    decode: deserialize_point,
    placeholder: Point(0.0, 0.0),
    reading: ReadByType,
  )

pub const line =
  Codec(
    name: "line",
    gleam_type: "Line",
    format: BinaryFormat,
    accepts: is_line_accepted,
    encode: serialize_line,
    decode: deserialize_line,
    placeholder: Line(0.0, 1.0, 0.0),
    reading: ReadByType,
  )

pub const line_segment =
  Codec(
    name: "line segment",
    gleam_type: "LineSegment",
    format: BinaryFormat,
    accepts: is_line_segment_accepted,
    encode: serialize_line_segment,
    decode: deserialize_line_segment,
    placeholder: LineSegment(Point(0.0, 0.0), Point(0.0, 0.0)),
    reading: ReadByType,
  )

pub const box =
  Codec(
    name: "box",
    gleam_type: "Box",
    format: BinaryFormat,
    accepts: is_box_accepted,
    encode: serialize_box,
    decode: deserialize_box,
    placeholder: Box(Point(0.0, 0.0), Point(0.0, 0.0)),
    reading: ReadByType,
  )

pub const path =
  Codec(
    name: "path",
    gleam_type: "Path",
    format: BinaryFormat,
    accepts: is_path_accepted,
    encode: serialize_path,
    decode: deserialize_path,
    placeholder: Path(True, []),
    reading: ReadByType,
  )

pub const polygon =
  Codec(
    name: "polygon",
    gleam_type: "Polygon",
    format: BinaryFormat,
    accepts: is_polygon_accepted,
    encode: serialize_polygon,
    decode: deserialize_polygon,
    placeholder: Polygon([]),
    reading: ReadByType,
  )

pub const circle =
  Codec(
    name: "circle",
    gleam_type: "Circle",
    format: BinaryFormat,
    accepts: is_circle_accepted,
    encode: serialize_circle,
    decode: deserialize_circle,
    placeholder: Circle(Point(0.0, 0.0), 0.0),
    reading: ReadByType,
  )

pub const json =
  Codec(
    name: "json",
    gleam_type: "Json",
    format: BinaryFormat,
    accepts: is_json_accepted,
    encode: serialize_json,
    decode: deserialize_json,
    placeholder: null,
    reading: ReadByType,
  )

pub const jsonb =
  Codec(
    name: "jsonb",
    gleam_type: "Json",
    format: BinaryFormat,
    accepts: is_jsonb_accepted,
    encode: serialize_jsonb,
    decode: deserialize_jsonb,
    placeholder: null,
    reading: ReadByType,
  )

pub const ip_network =
  Codec(
    name: "ip network",
    gleam_type: "IpNetwork",
    format: BinaryFormat,
    accepts: is_ip_network_accepted,
    encode: serialize_ip_network,
    decode: deserialize_ip_network,
    placeholder: IpNetwork(Ipv4(0, 0, 0, 0), 32),
    reading: ReadByType,
  )

pub const mac_address =
  Codec(
    name: "mac address",
    gleam_type: "MacAddress",
    format: BinaryFormat,
    accepts: is_mac_address_accepted,
    encode: serialize_mac_address,
    decode: deserialize_mac_address,
    placeholder: placeholder_mac_address,
    reading: ReadByType,
  )

/// `numeric`, as its exact text, in the binary format.
pub const numeric =
  Codec(
    name: "numeric",
    gleam_type: "String",
    format: BinaryFormat,
    accepts: is_numeric_accepted,
    encode: serialize_numeric,
    decode: deserialize_numeric,
    placeholder: "0",
    reading: ReadByType,
  )

pub const text_search_vector =
  Codec(
    name: "text search vector",
    gleam_type: "TsVector",
    format: BinaryFormat,
    accepts: is_text_search_vector_accepted,
    encode: serialize_text_search_vector,
    decode: deserialize_text_search_vector,
    placeholder: [],
    reading: ReadByType,
  )

pub const text_search_query =
  Codec(
    name: "text search query",
    gleam_type: "TsQuery",
    format: BinaryFormat,
    accepts: is_text_search_query_accepted,
    encode: serialize_text_search_query,
    decode: deserialize_text_search_query,
    placeholder: EmptyQuery,
    reading: ReadByType,
  )

pub const tid_codec =
  Codec(
    name: "tid",
    gleam_type: "Tid",
    format: BinaryFormat,
    accepts: is_tid_accepted,
    encode: serialize_tid,
    decode: deserialize_tid,
    placeholder: Tid(0, 0),
    reading: ReadByType,
  )

pub const date =
  Codec(
    name: "date",
    gleam_type: "Date",
    format: BinaryFormat,
    accepts: is_date_accepted,
    encode: serialize_date,
    decode: deserialize_date,
    placeholder: Date(2000, January, 1),
    reading: ReadByType,
  )

pub const date_or_infinite =
  Codec(
    name: "date or infinite",
    gleam_type: "MaybeInfinite(Date)",
    format: BinaryFormat,
    accepts: is_date_accepted,
    encode: serialize_infinite_date,
    decode: deserialize_infinite_date,
    placeholder: PositiveInfinity,
    reading: ReadByType,
  )

pub const time =
  Codec(
    name: "time",
    gleam_type: "TimeOfDay",
    format: BinaryFormat,
    accepts: is_time_accepted,
    encode: serialize_time,
    decode: deserialize_time,
    placeholder: TimeOfDay(0, 0, 0, 0),
    reading: ReadByType,
  )

pub const time_with_offset =
  Codec(
    name: "time with offset",
    gleam_type: "TimeWithOffset",
    format: BinaryFormat,
    accepts: is_time_with_offset_accepted,
    encode: serialize_time_with_offset,
    decode: deserialize_time_with_offset,
    placeholder: TimeWithOffset(TimeOfDay(0, 0, 0, 0), 0),
    reading: ReadByType,
  )

pub const timestamp_codec =
  Codec(
    name: "timestamp",
    gleam_type: "Timestamp",
    format: BinaryFormat,
    accepts: is_timestamp_accepted,
    encode: serialize_timestamp,
    decode: deserialize_timestamp,
    placeholder: unix_epoch,
    reading: ReadByType,
  )

pub const timestamp_or_infinite =
  Codec(
    name: "timestamp or infinite",
    gleam_type: "MaybeInfinite(Timestamp)",
    format: BinaryFormat,
    accepts: is_timestamp_accepted,
    encode: serialize_infinite_timestamp,
    decode: deserialize_infinite_timestamp,
    placeholder: PositiveInfinity,
    reading: ReadByType,
  )

pub const timestamp_with_time_zone =
  Codec(
    name: "timestamp with time zone",
    gleam_type: "Timestamp",
    format: BinaryFormat,
    accepts: is_timestamp_with_time_zone_accepted,
    encode: serialize_timestamp,
    decode: deserialize_timestamp,
    placeholder: unix_epoch,
    reading: ReadByType,
  )

pub const timestamp_with_time_zone_or_infinite =
  Codec(
    name: "timestamp with time zone or infinite",
    gleam_type: "MaybeInfinite(Timestamp)",
    format: BinaryFormat,
    accepts: is_timestamp_with_time_zone_accepted,
    encode: serialize_infinite_timestamp,
    decode: deserialize_infinite_timestamp,
    placeholder: PositiveInfinity,
    reading: ReadByType,
  )

pub const interval =
  Codec(
    name: "interval",
    gleam_type: "Interval",
    format: BinaryFormat,
    accepts: is_interval_accepted,
    encode: serialize_interval,
    decode: deserialize_interval,
    placeholder: Interval(0, 0, 0),
    reading: ReadByType,
  )

pub const interval_or_infinite =
  Codec(
    name: "interval or infinite",
    gleam_type: "MaybeInfinite(Interval)",
    format: BinaryFormat,
    accepts: is_interval_accepted,
    encode: serialize_infinite_interval,
    decode: deserialize_infinite_interval,
    placeholder: PositiveInfinity,
    reading: ReadByType,
  )

pub const vector =
  Codec(
    name: "vector",
    gleam_type: "Vector",
    format: BinaryFormat,
    accepts: is_vector_accepted,
    encode: serialize_vector,
    decode: deserialize_vector,
    placeholder: placeholder_vector,
    reading: ReadByType,
  )

pub const half_vector =
  Codec(
    name: "half vector",
    gleam_type: "HalfVector",
    format: BinaryFormat,
    accepts: is_half_vector_accepted,
    encode: serialize_half_vector,
    decode: deserialize_half_vector,
    placeholder: placeholder_half_vector,
    reading: ReadByType,
  )

pub const sparse_vector =
  Codec(
    name: "sparse vector",
    gleam_type: "SparseVector",
    format: BinaryFormat,
    accepts: is_sparse_vector_accepted,
    encode: serialize_sparse_vector,
    decode: deserialize_sparse_vector,
    placeholder: placeholder_sparse_vector,
    reading: ReadByType,
  )

pub const int =
  Codec(
    name: "int",
    gleam_type: "Int",
    format: BinaryFormat,
    accepts: is_int_accepted,
    encode: serialize_int,
    decode: deserialize_int,
    placeholder: 0,
    reading: ReadByType,
  )

pub const float =
  Codec(
    name: "float",
    gleam_type: "Float",
    format: BinaryFormat,
    accepts: is_float_accepted,
    encode: serialize_float,
    decode: deserialize_float,
    placeholder: 0.0,
    reading: ReadByType,
  )

pub const bool =
  Codec(
    name: "bool",
    gleam_type: "Bool",
    format: BinaryFormat,
    accepts: is_bool_accepted,
    encode: serialize_bool,
    decode: deserialize_bool,
    placeholder: False,
    reading: ReadByType,
  )

pub const text =
  Codec(
    name: "text",
    gleam_type: "String",
    format: BinaryFormat,
    accepts: is_text_accepted,
    encode: serialize_text,
    decode: deserialize_text,
    placeholder: "",
    reading: ReadByType,
  )

pub const bytea =
  Codec(
    name: "bytea",
    gleam_type: "BitArray",
    format: BinaryFormat,
    accepts: is_bytea_accepted,
    encode: serialize_bytea,
    decode: deserialize_bytea,
    placeholder: <<>>,
    reading: ReadByType,
  )

pub const uuid =
  Codec(
    name: "uuid",
    gleam_type: "Uuid",
    format: BinaryFormat,
    accepts: is_uuid_accepted,
    encode: serialize_uuid,
    decode: deserialize_uuid,
    placeholder: nil,
    reading: ReadByType,
  )

pub const money =
  Codec(
    name: "money",
    gleam_type: "Int",
    format: BinaryFormat,
    accepts: is_money_accepted,
    encode: serialize_money,
    decode: deserialize_money,
    placeholder: 0,
    reading: ReadByType,
  )

pub const log_sequence_number =
  Codec(
    name: "log sequence number",
    gleam_type: "Int",
    format: BinaryFormat,
    accepts: is_log_sequence_number_accepted,
    encode: serialize_unsigned_int8,
    decode: deserialize_unsigned_int8,
    placeholder: 0,
    reading: ReadByType,
  )

pub const transaction_id =
  Codec(
    name: "transaction id",
    gleam_type: "Int",
    format: BinaryFormat,
    accepts: is_transaction_id_accepted,
    encode: serialize_unsigned_int8,
    decode: deserialize_unsigned_int8,
    placeholder: 0,
    reading: ReadByType,
  )

pub const xml =
  Codec(
    name: "xml",
    gleam_type: "String",
    format: BinaryFormat,
    accepts: is_xml_accepted,
    encode: serialize_text,
    decode: deserialize_text,
    placeholder: "",
    reading: ReadByType,
  )

pub const json_path =
  Codec(
    name: "json path",
    gleam_type: "String",
    format: BinaryFormat,
    accepts: is_json_path_accepted,
    encode: serialize_versioned_text,
    decode: deserialize_versioned_text,
    placeholder: "",
    reading: ReadByType,
  )

pub const label_path =
  Codec(
    name: "label path",
    gleam_type: "String",
    format: BinaryFormat,
    accepts: is_label_path_accepted,
    encode: serialize_versioned_text,
    decode: deserialize_versioned_text,
    placeholder: "",
    reading: ReadByType,
  )

pub const label_path_query =
  Codec(
    name: "label path query",
    gleam_type: "String",
    format: BinaryFormat,
    accepts: is_label_path_query_accepted,
    encode: serialize_versioned_text,
    decode: deserialize_versioned_text,
    placeholder: "",
    reading: ReadByType,
  )

pub const label_path_text_query =
  Codec(
    name: "label path text query",
    gleam_type: "String",
    format: BinaryFormat,
    accepts: is_label_path_text_query_accepted,
    encode: serialize_versioned_text,
    decode: deserialize_versioned_text,
    placeholder: "",
    reading: ReadByType,
  )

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
    origin: TextOrigin(to_text: serialize_dynamic_text(to_text, _)),
    read: fn(content, origin) { parse_through_text(content, origin, parse) },
  )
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
pub fn get_type_validator(
  codec: Codec(a),
) -> fn(TypeDescription, TypeLookup) -> Bool {
  codec.accepts
}

/// The function of the codec that writes a value, with no domain resolved.
pub fn get_encoder(
  codec: Codec(a),
) -> fn(a, TypeDescription, TypeLookup) -> Result(Cell, String) {
  codec.encode
}

/// The function of the codec that reads a cell, with no domain resolved.
pub fn get_decoder(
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
pub fn get_gleam_type(codec: Codec(a)) -> String {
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
  codec.accepts(find_domain(description, lookup), lookup)
}

/// Writes a value for a parameter of a type.
pub fn encode(
  codec: Codec(a),
  value: a,
  description: TypeDescription,
  lookup: TypeLookup,
) -> Result(Cell, String) {
  codec.encode(value, find_domain(description, lookup), lookup)
}

/// Reads a cell of a column of a type.
pub fn decode(
  codec: Codec(a),
  value: Cell,
  description: TypeDescription,
  lookup: TypeLookup,
) -> Result(a, DecodeIssue) {
  codec.decode(value, find_domain(description, lookup), lookup)
}

fn serialize_dynamic_text(
  to_text: fn(a) -> Result(String, String),
  content: Dynamic,
) -> Result(String, String) {
  to_text(coerce(content))
}

fn parse_through_text(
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

fn find_domain_base(
  description: TypeDescription,
  base_type_id: Int,
  lookup: TypeLookup,
) -> TypeDescription {
  case lookup(base_type_id) {
    Ok(base) -> find_domain(base, lookup)
    Error(Nil) -> description
  }
}

// A domain reads and writes as its base type. A domain whose base cannot
// be found stays a domain, which no codec takes.
fn find_domain(
  description: TypeDescription,
  lookup: TypeLookup,
) -> TypeDescription {
  case description.kind {
    Domain(base_type_id:) -> find_domain_base(description, base_type_id, lookup)
    Base
    | Enum(..)
    | Composite(..)
    | Range(..)
    | Multirange(..)
    | Array(..)
    | Pseudo -> description
  }
}
