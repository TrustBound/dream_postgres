//// The codec type and its helpers, for the modules of Dream Postgres that
//// define codecs. An app uses `dream_postgres/codec` and never this module.
////
//// The type is opaque: the rest of the package builds a codec with `new`,
//// and reads its parts with the functions of this module. The built-in
//// codecs are constants here, because only this module can build a
//// constant of the type. Each family module holds the functions that a
//// built-in codec of its family points at.

import dream_postgres/geometry as geometry_values
import dream_postgres/internal/codec/bit_string as bit_string_codecs
import dream_postgres/internal/codec/geometry as geometry_codecs
import dream_postgres/internal/codec/json as json_codecs
import dream_postgres/internal/codec/network as network_codecs
import dream_postgres/internal/codec/numeric as numeric_codecs
import dream_postgres/internal/codec/scalar as scalar_codecs
import dream_postgres/internal/codec/text_search as text_search_codecs
import dream_postgres/internal/codec/tid as tid_codecs
import dream_postgres/internal/codec/time as time_codecs
import dream_postgres/internal/codec/value_reading.{
  type DecodeIssue, type TypeLookup,
}
import dream_postgres/internal/codec/vector as vector_codecs
import dream_postgres/internal/codec/versioned_text as versioned_text_codecs
import dream_postgres/internal/driver/message.{type Format, BinaryFormat}
import dream_postgres/json as json_values
import dream_postgres/network as network_values
import dream_postgres/raw.{
  type Cell, type TypeDescription, Array, Base, Composite, Domain, Enum,
  Multirange, Pseudo, Range,
}
import dream_postgres/text_search as text_search_values
import dream_postgres/tid as tid_values
import dream_postgres/time as time_values
import dream_postgres/vector as vector_values
import dream_uuid
import gleam/dynamic.{type Dynamic}
import gleam/result
import gleam/time/calendar
import gleam/time/timestamp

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
      |> result.try(parse)
      |> result.map_error(UnreadableText)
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
    accepts: bit_string_codecs.accepts_bit_string,
    encode: bit_string_codecs.encode_bit_string,
    decode: bit_string_codecs.decode_bit_string,
    placeholder: <<>>,
    reading: ReadByType,
  )

pub const point =
  Codec(
    name: "point",
    gleam_type: "Point",
    format: BinaryFormat,
    accepts: geometry_codecs.accepts_point,
    encode: geometry_codecs.encode_point,
    decode: geometry_codecs.decode_point,
    placeholder: geometry_values.Point(0.0, 0.0),
    reading: ReadByType,
  )

pub const line =
  Codec(
    name: "line",
    gleam_type: "Line",
    format: BinaryFormat,
    accepts: geometry_codecs.accepts_line,
    encode: geometry_codecs.encode_line,
    decode: geometry_codecs.decode_line,
    placeholder: geometry_values.Line(0.0, 1.0, 0.0),
    reading: ReadByType,
  )

pub const line_segment =
  Codec(
    name: "line segment",
    gleam_type: "LineSegment",
    format: BinaryFormat,
    accepts: geometry_codecs.accepts_line_segment,
    encode: geometry_codecs.encode_line_segment,
    decode: geometry_codecs.decode_line_segment,
    placeholder: geometry_values.LineSegment(
      geometry_values.Point(0.0, 0.0),
      geometry_values.Point(0.0, 0.0),
    ),
    reading: ReadByType,
  )

pub const box =
  Codec(
    name: "box",
    gleam_type: "Box",
    format: BinaryFormat,
    accepts: geometry_codecs.accepts_box,
    encode: geometry_codecs.encode_box,
    decode: geometry_codecs.decode_box,
    placeholder: geometry_values.Box(
      geometry_values.Point(0.0, 0.0),
      geometry_values.Point(0.0, 0.0),
    ),
    reading: ReadByType,
  )

pub const path =
  Codec(
    name: "path",
    gleam_type: "Path",
    format: BinaryFormat,
    accepts: geometry_codecs.accepts_path,
    encode: geometry_codecs.encode_path,
    decode: geometry_codecs.decode_path,
    placeholder: geometry_values.Path(True, []),
    reading: ReadByType,
  )

pub const polygon =
  Codec(
    name: "polygon",
    gleam_type: "Polygon",
    format: BinaryFormat,
    accepts: geometry_codecs.accepts_polygon,
    encode: geometry_codecs.encode_polygon,
    decode: geometry_codecs.decode_polygon,
    placeholder: geometry_values.Polygon([]),
    reading: ReadByType,
  )

pub const circle =
  Codec(
    name: "circle",
    gleam_type: "Circle",
    format: BinaryFormat,
    accepts: geometry_codecs.accepts_circle,
    encode: geometry_codecs.encode_circle,
    decode: geometry_codecs.decode_circle,
    placeholder: geometry_values.Circle(geometry_values.Point(0.0, 0.0), 0.0),
    reading: ReadByType,
  )

pub const json =
  Codec(
    name: "json",
    gleam_type: "Json",
    format: BinaryFormat,
    accepts: json_codecs.accepts_json,
    encode: json_codecs.encode_json,
    decode: json_codecs.decode_json,
    placeholder: json_values.null,
    reading: ReadByType,
  )

pub const jsonb =
  Codec(
    name: "jsonb",
    gleam_type: "Json",
    format: BinaryFormat,
    accepts: json_codecs.accepts_jsonb,
    encode: json_codecs.encode_jsonb,
    decode: json_codecs.decode_jsonb,
    placeholder: json_values.null,
    reading: ReadByType,
  )

pub const ip_network =
  Codec(
    name: "ip network",
    gleam_type: "IpNetwork",
    format: BinaryFormat,
    accepts: network_codecs.accepts_ip_network,
    encode: network_codecs.encode_ip_network,
    decode: network_codecs.decode_ip_network,
    placeholder: network_values.IpNetwork(network_values.Ipv4(0, 0, 0, 0), 32),
    reading: ReadByType,
  )

pub const mac_address =
  Codec(
    name: "mac address",
    gleam_type: "MacAddress",
    format: BinaryFormat,
    accepts: network_codecs.accepts_mac_address,
    encode: network_codecs.encode_mac_address,
    decode: network_codecs.decode_mac_address,
    placeholder: network_values.placeholder_mac_address,
    reading: ReadByType,
  )

/// `numeric`, as its exact text, in the binary format.
pub const numeric =
  Codec(
    name: "numeric",
    gleam_type: "String",
    format: BinaryFormat,
    accepts: numeric_codecs.accepts_numeric,
    encode: numeric_codecs.encode_numeric,
    decode: numeric_codecs.decode_numeric,
    placeholder: "0",
    reading: ReadByType,
  )

pub const text_search_vector =
  Codec(
    name: "text search vector",
    gleam_type: "TsVector",
    format: BinaryFormat,
    accepts: text_search_codecs.accepts_text_search_vector,
    encode: text_search_codecs.encode_text_search_vector,
    decode: text_search_codecs.decode_text_search_vector,
    placeholder: [],
    reading: ReadByType,
  )

pub const text_search_query =
  Codec(
    name: "text search query",
    gleam_type: "TsQuery",
    format: BinaryFormat,
    accepts: text_search_codecs.accepts_text_search_query,
    encode: text_search_codecs.encode_text_search_query,
    decode: text_search_codecs.decode_text_search_query,
    placeholder: text_search_values.EmptyQuery,
    reading: ReadByType,
  )

pub const tid_codec =
  Codec(
    name: "tid",
    gleam_type: "Tid",
    format: BinaryFormat,
    accepts: tid_codecs.accepts_tid,
    encode: tid_codecs.encode_tid,
    decode: tid_codecs.decode_tid,
    placeholder: tid_values.Tid(0, 0),
    reading: ReadByType,
  )

pub const date =
  Codec(
    name: "date",
    gleam_type: "Date",
    format: BinaryFormat,
    accepts: time_codecs.accepts_date,
    encode: time_codecs.encode_date,
    decode: time_codecs.decode_date,
    placeholder: calendar.Date(2000, calendar.January, 1),
    reading: ReadByType,
  )

pub const date_or_infinite =
  Codec(
    name: "date or infinite",
    gleam_type: "MaybeInfinite(Date)",
    format: BinaryFormat,
    accepts: time_codecs.accepts_date,
    encode: time_codecs.encode_infinite_date,
    decode: time_codecs.decode_infinite_date,
    placeholder: time_values.PositiveInfinity,
    reading: ReadByType,
  )

pub const time =
  Codec(
    name: "time",
    gleam_type: "TimeOfDay",
    format: BinaryFormat,
    accepts: time_codecs.accepts_time,
    encode: time_codecs.encode_time,
    decode: time_codecs.decode_time,
    placeholder: calendar.TimeOfDay(0, 0, 0, 0),
    reading: ReadByType,
  )

pub const time_with_offset =
  Codec(
    name: "time with offset",
    gleam_type: "TimeWithOffset",
    format: BinaryFormat,
    accepts: time_codecs.accepts_time_with_offset,
    encode: time_codecs.encode_time_with_offset,
    decode: time_codecs.decode_time_with_offset,
    placeholder: time_values.TimeWithOffset(calendar.TimeOfDay(0, 0, 0, 0), 0),
    reading: ReadByType,
  )

pub const timestamp_codec =
  Codec(
    name: "timestamp",
    gleam_type: "Timestamp",
    format: BinaryFormat,
    accepts: time_codecs.accepts_timestamp,
    encode: time_codecs.encode_timestamp,
    decode: time_codecs.decode_timestamp,
    placeholder: timestamp.unix_epoch,
    reading: ReadByType,
  )

pub const timestamp_or_infinite =
  Codec(
    name: "timestamp or infinite",
    gleam_type: "MaybeInfinite(Timestamp)",
    format: BinaryFormat,
    accepts: time_codecs.accepts_timestamp,
    encode: time_codecs.encode_infinite_timestamp,
    decode: time_codecs.decode_infinite_timestamp,
    placeholder: time_values.PositiveInfinity,
    reading: ReadByType,
  )

pub const timestamp_with_time_zone =
  Codec(
    name: "timestamp with time zone",
    gleam_type: "Timestamp",
    format: BinaryFormat,
    accepts: time_codecs.accepts_timestamp_with_time_zone,
    encode: time_codecs.encode_timestamp,
    decode: time_codecs.decode_timestamp,
    placeholder: timestamp.unix_epoch,
    reading: ReadByType,
  )

pub const timestamp_with_time_zone_or_infinite =
  Codec(
    name: "timestamp with time zone or infinite",
    gleam_type: "MaybeInfinite(Timestamp)",
    format: BinaryFormat,
    accepts: time_codecs.accepts_timestamp_with_time_zone,
    encode: time_codecs.encode_infinite_timestamp,
    decode: time_codecs.decode_infinite_timestamp,
    placeholder: time_values.PositiveInfinity,
    reading: ReadByType,
  )

pub const interval =
  Codec(
    name: "interval",
    gleam_type: "Interval",
    format: BinaryFormat,
    accepts: time_codecs.accepts_interval,
    encode: time_codecs.encode_interval,
    decode: time_codecs.decode_interval,
    placeholder: time_values.Interval(0, 0, 0),
    reading: ReadByType,
  )

pub const interval_or_infinite =
  Codec(
    name: "interval or infinite",
    gleam_type: "MaybeInfinite(Interval)",
    format: BinaryFormat,
    accepts: time_codecs.accepts_interval,
    encode: time_codecs.encode_infinite_interval,
    decode: time_codecs.decode_infinite_interval,
    placeholder: time_values.PositiveInfinity,
    reading: ReadByType,
  )

pub const vector =
  Codec(
    name: "vector",
    gleam_type: "Vector",
    format: BinaryFormat,
    accepts: vector_codecs.accepts_vector,
    encode: vector_codecs.encode_vector,
    decode: vector_codecs.decode_vector,
    placeholder: vector_values.placeholder_vector,
    reading: ReadByType,
  )

pub const half_vector =
  Codec(
    name: "half vector",
    gleam_type: "HalfVector",
    format: BinaryFormat,
    accepts: vector_codecs.accepts_half_vector,
    encode: vector_codecs.encode_half_vector,
    decode: vector_codecs.decode_half_vector,
    placeholder: vector_values.placeholder_half_vector,
    reading: ReadByType,
  )

pub const sparse_vector =
  Codec(
    name: "sparse vector",
    gleam_type: "SparseVector",
    format: BinaryFormat,
    accepts: vector_codecs.accepts_sparse_vector,
    encode: vector_codecs.encode_sparse_vector,
    decode: vector_codecs.decode_sparse_vector,
    placeholder: vector_values.placeholder_sparse_vector,
    reading: ReadByType,
  )

pub const int =
  Codec(
    name: "int",
    gleam_type: "Int",
    format: BinaryFormat,
    accepts: scalar_codecs.accepts_int,
    encode: scalar_codecs.encode_int,
    decode: scalar_codecs.decode_int,
    placeholder: 0,
    reading: ReadByType,
  )

pub const float =
  Codec(
    name: "float",
    gleam_type: "Float",
    format: BinaryFormat,
    accepts: scalar_codecs.accepts_float,
    encode: scalar_codecs.encode_float,
    decode: scalar_codecs.decode_float,
    placeholder: 0.0,
    reading: ReadByType,
  )

pub const bool =
  Codec(
    name: "bool",
    gleam_type: "Bool",
    format: BinaryFormat,
    accepts: scalar_codecs.accepts_bool,
    encode: scalar_codecs.encode_bool,
    decode: scalar_codecs.decode_bool,
    placeholder: False,
    reading: ReadByType,
  )

pub const text =
  Codec(
    name: "text",
    gleam_type: "String",
    format: BinaryFormat,
    accepts: scalar_codecs.accepts_text,
    encode: scalar_codecs.encode_text,
    decode: scalar_codecs.decode_text,
    placeholder: "",
    reading: ReadByType,
  )

pub const bytea =
  Codec(
    name: "bytea",
    gleam_type: "BitArray",
    format: BinaryFormat,
    accepts: scalar_codecs.accepts_bytea,
    encode: scalar_codecs.encode_bytea,
    decode: scalar_codecs.decode_bytea,
    placeholder: <<>>,
    reading: ReadByType,
  )

pub const uuid =
  Codec(
    name: "uuid",
    gleam_type: "Uuid",
    format: BinaryFormat,
    accepts: scalar_codecs.accepts_uuid,
    encode: scalar_codecs.encode_uuid,
    decode: scalar_codecs.decode_uuid,
    placeholder: dream_uuid.nil,
    reading: ReadByType,
  )

pub const money =
  Codec(
    name: "money",
    gleam_type: "Int",
    format: BinaryFormat,
    accepts: scalar_codecs.accepts_money,
    encode: scalar_codecs.encode_money,
    decode: scalar_codecs.decode_money,
    placeholder: 0,
    reading: ReadByType,
  )

pub const log_sequence_number =
  Codec(
    name: "log sequence number",
    gleam_type: "Int",
    format: BinaryFormat,
    accepts: scalar_codecs.accepts_log_sequence_number,
    encode: scalar_codecs.encode_unsigned_int8,
    decode: scalar_codecs.decode_unsigned_int8,
    placeholder: 0,
    reading: ReadByType,
  )

pub const transaction_id =
  Codec(
    name: "transaction id",
    gleam_type: "Int",
    format: BinaryFormat,
    accepts: scalar_codecs.accepts_transaction_id,
    encode: scalar_codecs.encode_unsigned_int8,
    decode: scalar_codecs.decode_unsigned_int8,
    placeholder: 0,
    reading: ReadByType,
  )

pub const xml =
  Codec(
    name: "xml",
    gleam_type: "String",
    format: BinaryFormat,
    accepts: scalar_codecs.accepts_xml,
    encode: scalar_codecs.encode_text,
    decode: scalar_codecs.decode_text,
    placeholder: "",
    reading: ReadByType,
  )

pub const json_path =
  Codec(
    name: "json path",
    gleam_type: "String",
    format: BinaryFormat,
    accepts: versioned_text_codecs.accepts_json_path,
    encode: versioned_text_codecs.encode_versioned_text,
    decode: versioned_text_codecs.decode_versioned_text,
    placeholder: "",
    reading: ReadByType,
  )

pub const label_path =
  Codec(
    name: "label path",
    gleam_type: "String",
    format: BinaryFormat,
    accepts: versioned_text_codecs.accepts_label_path,
    encode: versioned_text_codecs.encode_versioned_text,
    decode: versioned_text_codecs.decode_versioned_text,
    placeholder: "",
    reading: ReadByType,
  )

pub const label_path_query =
  Codec(
    name: "label path query",
    gleam_type: "String",
    format: BinaryFormat,
    accepts: versioned_text_codecs.accepts_label_path_query,
    encode: versioned_text_codecs.encode_versioned_text,
    decode: versioned_text_codecs.decode_versioned_text,
    placeholder: "",
    reading: ReadByType,
  )

pub const label_path_text_query =
  Codec(
    name: "label path text query",
    gleam_type: "String",
    format: BinaryFormat,
    accepts: versioned_text_codecs.accepts_label_path_text_query,
    encode: versioned_text_codecs.encode_versioned_text,
    decode: versioned_text_codecs.decode_versioned_text,
    placeholder: "",
    reading: ReadByType,
  )
