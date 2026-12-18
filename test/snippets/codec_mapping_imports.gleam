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

/// The name of each codec of the mappings.
pub fn mapped_codec_names() -> List(String) {
  [
    codec.get_codec_name(int),
    codec.get_codec_name(float),
    codec.get_codec_name(bool),
    codec.get_codec_name(text),
    codec.get_codec_name(xml),
    codec.get_codec_name(json_path),
    codec.get_codec_name(bytea),
    codec.get_codec_name(money),
    codec.get_codec_name(log_sequence_number),
    codec.get_codec_name(transaction_id),
    codec.get_codec_name(uuid),
    codec.get_codec_name(numeric),
    codec.get_codec_name(json),
    codec.get_codec_name(jsonb),
    codec.get_codec_name(date),
    codec.get_codec_name(date_or_infinite),
    codec.get_codec_name(time),
    codec.get_codec_name(time_with_offset),
    codec.get_codec_name(timestamp),
    codec.get_codec_name(timestamp_or_infinite),
    codec.get_codec_name(timestamp_with_time_zone),
    codec.get_codec_name(timestamp_with_time_zone_or_infinite),
    codec.get_codec_name(interval),
    codec.get_codec_name(interval_or_infinite),
    codec.get_codec_name(ip_network),
    codec.get_codec_name(mac_address),
    codec.get_codec_name(bit_string),
    codec.get_codec_name(tid),
    codec.get_codec_name(hstore()),
    codec.get_codec_name(point),
    codec.get_codec_name(line),
    codec.get_codec_name(line_segment),
    codec.get_codec_name(box),
    codec.get_codec_name(path),
    codec.get_codec_name(polygon),
    codec.get_codec_name(circle),
    codec.get_codec_name(text_search_vector),
    codec.get_codec_name(text_search_query),
    codec.get_codec_name(label_path),
    codec.get_codec_name(label_path_query),
    codec.get_codec_name(label_path_text_query),
    codec.get_codec_name(vector),
    codec.get_codec_name(half_vector),
    codec.get_codec_name(sparse_vector),
  ]
}
