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
  )
}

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
) -> Codec(a) {
  Codec(name:, gleam_type:, format:, accepts:, encode:, decode:, placeholder:)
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
  )
