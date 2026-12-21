//// Every import line of `codec.standard_codecs`, merged by module, with
//// each name used, so that the test build proves that the lines compile.
//// `codec_mapping_test` checks that these imports are the imports of the
//// mappings.

import dream_postgres/codec.{
  bit_string, bool, box, bytea, circle, date, date_or_infinite, float,
  half_vector, hstore, int, interval, interval_or_infinite, ip_network, json,
  json_path, jsonb, label_path, label_path_query, label_path_text_query, line,
  line_segment, log_sequence_number, mac_address, money, numeric, path, point,
  polygon, sparse_vector, text, text_search_query, text_search_vector, tid, time,
  time_with_offset, timestamp, timestamp_or_infinite, timestamp_with_time_zone,
  timestamp_with_time_zone_or_infinite, transaction_id, uuid, vector, xml,
}
import dream_postgres/geometry.{
  type Box, type Circle, type Line, type LineSegment, type Path, type Point,
  type Polygon,
}
import dream_postgres/json.{type Json}
import dream_postgres/network.{type IpNetwork, type MacAddress}
import dream_postgres/text_search.{type TsQuery, type TsVector}
import dream_postgres/tid.{type Tid}
import dream_postgres/time.{
  type Interval, type MaybeInfinite, type TimeWithOffset,
}
import dream_postgres/vector.{type HalfVector, type SparseVector, type Vector}
import dream_uuid.{type Uuid}
import gleam/dict.{type Dict}
import gleam/option.{type Option}
import gleam/time/calendar.{type Date, type TimeOfDay}
import gleam/time/timestamp.{type Timestamp}

/// A value of each Gleam type of the mappings.
pub type MappedValues {
  MappedValues(
    uuid: Uuid,
    json: Json,
    date: Date,
    maybe_date: MaybeInfinite(Date),
    time_of_day: TimeOfDay,
    time_with_offset: TimeWithOffset,
    timestamp: Timestamp,
    interval: Interval,
    ip_network: IpNetwork,
    mac_address: MacAddress,
    tid: Tid,
    hstore: Dict(String, Option(String)),
    point: Point,
    line: Line,
    line_segment: LineSegment,
    box: Box,
    path: Path,
    polygon: Polygon,
    circle: Circle,
    text_search_vector: TsVector,
    text_search_query: TsQuery,
    vector: Vector,
    half_vector: HalfVector,
    sparse_vector: SparseVector,
  )
}

/// Reference each codec directly. A tuple keeps the distinct value types
/// and needs exactly the imports a generator would produce.
pub fn mapped_codecs() {
  #(
    int,
    float,
    bool,
    text,
    xml,
    json_path,
    bytea,
    money,
    log_sequence_number,
    transaction_id,
    uuid,
    numeric,
    json,
    jsonb,
    date,
    date_or_infinite,
    time,
    time_with_offset,
    timestamp,
    timestamp_or_infinite,
    timestamp_with_time_zone,
    timestamp_with_time_zone_or_infinite,
    interval,
    interval_or_infinite,
    ip_network,
    mac_address,
    bit_string,
    tid,
    hstore(),
    point,
    line,
    line_segment,
    box,
    path,
    polygon,
    circle,
    text_search_vector,
    text_search_query,
    label_path,
    label_path_query,
    label_path_text_query,
    vector,
    half_vector,
    sparse_vector,
  )
}
