//// The codecs of `date`, `time`, `timetz`, `timestamp`, `timestamptz` and
//// `interval`, in PostgreSQL's binary formats:
////
//// - `date`: days since 2000-01-01, as a signed 32-bit integer.
//// - `time`: microseconds since midnight, as a signed 64-bit integer.
//// - `timetz`: the time, then the offset in seconds WEST of UTC, 32 bits.
//// - `timestamp`, `timestamptz`: microseconds since 2000-01-01 00:00:00
////   (UTC for `timestamptz`), as a signed 64-bit integer.
//// - `interval`: microseconds (64 bits), days (32 bits), months (32 bits).
////
//// The largest and the smallest value of the integer are `infinity` and
//// `-infinity` for `date`, `timestamp` and `timestamptz`.

import dream_postgres/internal/codec/value_reading.{
  type DecodeIssue, type TypeLookup, OutOfRange, create_size_error, is_base,
  serialize_binary_bytes,
}
import dream_postgres/raw.{type Cell, type TypeDescription, Binary}
import dream_postgres/time.{
  type Interval, type MaybeInfinite, type TimeWithOffset, Finite, Interval,
  NegativeInfinity, PositiveInfinity, TimeWithOffset,
}
import gleam/int.{to_string}
import gleam/result.{try}
import gleam/time/calendar.{
  type Date, type TimeOfDay, TimeOfDay, is_valid_date, month_to_int, utc_offset,
}
import gleam/time/timestamp.{
  type Timestamp, from_calendar, from_unix_seconds,
  from_unix_seconds_and_nanoseconds, to_calendar,
  to_unix_seconds_and_nanoseconds,
}

// Seconds from 1970-01-01 to 2000-01-01, the epoch of PostgreSQL.
const postgres_epoch_unix_seconds = 946_684_800

const seconds_per_day = 86_400

const microseconds_per_second = 1_000_000

const microseconds_per_day = 86_400_000_000

const int32_largest = 2_147_483_647

const int32_smallest = -2_147_483_648

const int64_largest = 9_223_372_036_854_775_807

const int64_smallest = -9_223_372_036_854_775_808

// --- date ---------------------------------------------------------------------

pub fn is_date_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["date"])
}

pub fn serialize_date(
  value: Date,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  use days <- try(get_days_of_date(value))
  Ok(Binary(<<days:size(32)>>))
}

pub fn serialize_infinite_date(
  value: MaybeInfinite(Date),
  description: TypeDescription,
  lookup: TypeLookup,
) -> Result(Cell, String) {
  case value {
    Finite(value:) -> serialize_date(value, description, lookup)
    PositiveInfinity -> Ok(Binary(<<int32_largest:size(32)>>))
    NegativeInfinity -> Ok(Binary(<<int32_smallest:size(32)>>))
  }
}

pub fn deserialize_date(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Date, DecodeIssue) {
  use days <- try(get_int32_cell(value, description))
  deserialize_finite_days(days)
}

pub fn deserialize_infinite_date(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(MaybeInfinite(Date), DecodeIssue) {
  use days <- try(get_int32_cell(value, description))
  deserialize_days(days)
}

// --- time ---------------------------------------------------------------------

pub fn is_time_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["time"])
}

pub fn serialize_time(
  value: TimeOfDay,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  use microseconds <- try(get_microseconds_of_time(value))
  Ok(Binary(<<microseconds:size(64)>>))
}

pub fn deserialize_time(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(TimeOfDay, DecodeIssue) {
  use microseconds <- try(get_int64_cell(value, description))
  Ok(time_of_microseconds(microseconds))
}

// --- timetz -------------------------------------------------------------------

pub fn is_time_with_offset_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["timetz"])
}

pub fn serialize_time_with_offset(
  value: TimeWithOffset,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  use microseconds <- try(get_microseconds_of_time(value.time))
  // PostgreSQL's limit for a time zone offset is 15:59:59.
  case is_valid_offset(value) {
    True ->
      Ok(
        Binary(<<microseconds:size(64), { 0 - value.offset_seconds }:size(32)>>),
      )
    False ->
      Error(
        "the offset of "
        <> to_string(value.offset_seconds)
        <> " seconds is out of range for timetz",
      )
  }
}

pub fn deserialize_time_with_offset(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(TimeWithOffset, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  case bytes {
    <<microseconds:signed-size(64), seconds_west:signed-size(32)>> ->
      Ok(TimeWithOffset(time_of_microseconds(microseconds), 0 - seconds_west))
    _ -> Error(create_size_error(description, bytes))
  }
}

// --- timestamp and timestamptz ------------------------------------------------

pub fn is_timestamp_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["timestamp"])
}

pub fn is_timestamp_with_time_zone_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["timestamptz"])
}

// A timestamp as microseconds since the epoch of PostgreSQL, rounded to the
// nearest microsecond. The two largest and smallest values mean infinity.
pub fn serialize_timestamp(
  value: Timestamp,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  let #(seconds, nanoseconds) = to_unix_seconds_and_nanoseconds(value)
  let microseconds =
    { seconds - postgres_epoch_unix_seconds }
    * microseconds_per_second
    + round_to_microseconds(nanoseconds)
  case is_finite_timestamp(microseconds) {
    True -> Ok(Binary(<<microseconds:size(64)>>))
    False -> Error("the timestamp is out of range for PostgreSQL")
  }
}

pub fn serialize_infinite_timestamp(
  value: MaybeInfinite(Timestamp),
  description: TypeDescription,
  lookup: TypeLookup,
) -> Result(Cell, String) {
  case value {
    Finite(value:) -> serialize_timestamp(value, description, lookup)
    PositiveInfinity -> Ok(Binary(<<int64_largest:size(64)>>))
    NegativeInfinity -> Ok(Binary(<<int64_smallest:size(64)>>))
  }
}

pub fn deserialize_timestamp(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Timestamp, DecodeIssue) {
  use microseconds <- try(get_int64_cell(value, description))
  deserialize_finite_time(microseconds)
}

pub fn deserialize_infinite_timestamp(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(MaybeInfinite(Timestamp), DecodeIssue) {
  use microseconds <- try(get_int64_cell(value, description))
  deserialize_timestamp_value(microseconds)
}

// --- interval -----------------------------------------------------------------

pub fn is_interval_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["interval"])
}

pub fn serialize_interval(
  value: Interval,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  let Interval(months:, days:, microseconds:) = value
  // PostgreSQL 17 reads these two values as infinity and -infinity.
  case is_infinite_interval(months, days, microseconds) {
    True ->
      Error(
        "the interval of the largest or the smallest parts is infinite in PostgreSQL 17 and later; use interval_or_infinite",
      )
    False -> serialize_finite_interval(months, days, microseconds)
  }
}

pub fn deserialize_interval(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Interval, DecodeIssue) {
  use #(months, days, microseconds) <- try(get_interval_parts(
    value,
    description,
  ))
  get_finite_interval(months, days, microseconds)
}

// PostgreSQL 16 has no infinite interval: it reads these values as the
// largest and the smallest finite intervals.
pub fn serialize_infinite_interval(
  value: MaybeInfinite(Interval),
  description: TypeDescription,
  lookup: TypeLookup,
) -> Result(Cell, String) {
  case value {
    Finite(value:) -> serialize_interval(value, description, lookup)
    PositiveInfinity ->
      Ok(
        Binary(<<
          int64_largest:size(64),
          int32_largest:size(32),
          int32_largest:size(32),
        >>),
      )
    NegativeInfinity ->
      Ok(
        Binary(<<
          int64_smallest:size(64),
          int32_smallest:size(32),
          int32_smallest:size(32),
        >>),
      )
  }
}

pub fn deserialize_infinite_interval(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(MaybeInfinite(Interval), DecodeIssue) {
  use #(months, days, microseconds) <- try(get_interval_parts(
    value,
    description,
  ))
  deserialize_interval_parts(months, days, microseconds)
}

fn get_days_of_date(value: Date) -> Result(Int, String) {
  case is_valid_date(value) {
    False -> Error(format_date_text(value) <> " is not a valid date")
    True -> validate_day(value)
  }
}

fn validate_day(value: Date) -> Result(Int, String) {
  let #(seconds, _) =
    from_calendar(date: value, time: TimeOfDay(0, 0, 0, 0), offset: utc_offset)
    |> to_unix_seconds_and_nanoseconds
  let days = { seconds - postgres_epoch_unix_seconds } / seconds_per_day
  case is_finite_day(days) {
    True -> Ok(days)
    False -> Error(format_date_text(value) <> " is out of range for date")
  }
}

fn date_of_days(days: Int) -> Date {
  let #(found, _) =
    from_unix_seconds(postgres_epoch_unix_seconds + days * seconds_per_day)
    |> to_calendar(utc_offset)
  found
}

fn format_date_text(value: Date) -> String {
  to_string(value.year)
  <> "-"
  <> to_string(month_to_int(value.month))
  <> "-"
  <> to_string(value.day)
}

// A time of day as microseconds since midnight, rounded to the nearest
// microsecond. PostgreSQL takes 24:00:00, and nothing later.
fn get_microseconds_of_time(value: TimeOfDay) -> Result(Int, String) {
  let TimeOfDay(hours:, minutes:, seconds:, nanoseconds:) = value
  let microseconds =
    { hours * 3600 + minutes * 60 + seconds }
    * microseconds_per_second
    + round_to_microseconds(nanoseconds)
  case is_valid_time(hours, minutes, seconds, nanoseconds, microseconds) {
    True -> Ok(microseconds)
    False ->
      Error("the time of day " <> format_time_text(value) <> " is out of range")
  }
}

fn time_of_microseconds(microseconds: Int) -> TimeOfDay {
  let seconds = microseconds / microseconds_per_second
  TimeOfDay(
    hours: seconds / 3600,
    minutes: seconds % 3600 / 60,
    seconds: seconds % 60,
    nanoseconds: microseconds % microseconds_per_second * 1000,
  )
}

fn format_time_text(value: TimeOfDay) -> String {
  to_string(value.hours)
  <> ":"
  <> to_string(value.minutes)
  <> ":"
  <> to_string(value.seconds)
  <> "."
  <> to_string(value.nanoseconds)
}

// Gleam's division rounds toward zero, so a time before the epoch moves
// one second down to keep the nanoseconds positive.
fn timestamp_of_microseconds(microseconds: Int) -> Timestamp {
  let whole_seconds = microseconds / microseconds_per_second
  let rest = microseconds % microseconds_per_second
  let #(seconds, positive_rest) = case rest < 0 {
    True -> #(whole_seconds - 1, rest + microseconds_per_second)
    False -> #(whole_seconds, rest)
  }
  from_unix_seconds_and_nanoseconds(
    postgres_epoch_unix_seconds + seconds,
    positive_rest * 1000,
  )
}

fn is_infinite_interval(months: Int, days: Int, microseconds: Int) -> Bool {
  is_positive_infinity(months, days, microseconds)
  || is_negative_infinity(months, days, microseconds)
}

fn is_negative_infinity(months: Int, days: Int, microseconds: Int) -> Bool {
  #(months, days, microseconds)
  == #(int32_smallest, int32_smallest, int64_smallest)
}

fn serialize_finite_interval(
  months: Int,
  days: Int,
  microseconds: Int,
) -> Result(Cell, String) {
  case is_valid_interval(months, days, microseconds) {
    True ->
      Ok(Binary(<<microseconds:size(64), days:size(32), months:size(32)>>))
    False -> Error("a part of the interval is out of range for PostgreSQL")
  }
}

fn get_interval_parts(
  value: Cell,
  description: TypeDescription,
) -> Result(#(Int, Int, Int), DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  case bytes {
    <<
      microseconds:signed-size(64),
      days:signed-size(32),
      months:signed-size(32),
    >> -> Ok(#(months, days, microseconds))
    _ -> Error(create_size_error(description, bytes))
  }
}

fn get_finite_interval(
  months: Int,
  days: Int,
  microseconds: Int,
) -> Result(Interval, DecodeIssue) {
  case months, days, microseconds {
    2_147_483_647, 2_147_483_647, 9_223_372_036_854_775_807 ->
      Error(OutOfRange("infinity"))
    -2_147_483_648, -2_147_483_648, -9_223_372_036_854_775_808 ->
      Error(OutOfRange("-infinity"))
    _, _, _ -> Ok(Interval(months:, days:, microseconds:))
  }
}

// --- Helpers ------------------------------------------------------------------

fn is_int32(value: Int) -> Bool {
  value >= int32_smallest && value <= int32_largest
}

// Nanoseconds to the nearest microsecond, halves away from zero.
fn round_to_microseconds(nanoseconds: Int) -> Int {
  { nanoseconds + 500 } / 1000
}

fn get_int32_cell(
  value: Cell,
  description: TypeDescription,
) -> Result(Int, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  case bytes {
    <<number:signed-size(32)>> -> Ok(number)
    _ -> Error(create_size_error(description, bytes))
  }
}

fn get_int64_cell(
  value: Cell,
  description: TypeDescription,
) -> Result(Int, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  case bytes {
    <<number:signed-size(64)>> -> Ok(number)
    _ -> Error(create_size_error(description, bytes))
  }
}

fn deserialize_finite_days(days: Int) {
  case days {
    2_147_483_647 -> Error(OutOfRange("infinity"))
    -2_147_483_648 -> Error(OutOfRange("-infinity"))
    _ -> Ok(date_of_days(days))
  }
}

fn deserialize_days(days: Int) {
  case days {
    2_147_483_647 -> Ok(PositiveInfinity)
    -2_147_483_648 -> Ok(NegativeInfinity)
    _ -> Ok(Finite(date_of_days(days)))
  }
}

fn is_valid_offset(value: TimeWithOffset) -> Bool {
  value.offset_seconds > -57_600 && value.offset_seconds < 57_600
}

fn is_finite_timestamp(microseconds: Int) -> Bool {
  microseconds > int64_smallest && microseconds < int64_largest
}

fn deserialize_finite_time(microseconds: Int) {
  case microseconds {
    9_223_372_036_854_775_807 -> Error(OutOfRange("infinity"))
    -9_223_372_036_854_775_808 -> Error(OutOfRange("-infinity"))
    _ -> Ok(timestamp_of_microseconds(microseconds))
  }
}

fn deserialize_timestamp_value(microseconds: Int) {
  case microseconds {
    9_223_372_036_854_775_807 -> Ok(PositiveInfinity)
    -9_223_372_036_854_775_808 -> Ok(NegativeInfinity)
    _ -> Ok(Finite(timestamp_of_microseconds(microseconds)))
  }
}

fn deserialize_interval_parts(months: Int, days: Int, microseconds: Int) {
  case months, days, microseconds {
    2_147_483_647, 2_147_483_647, 9_223_372_036_854_775_807 ->
      Ok(PositiveInfinity)
    -2_147_483_648, -2_147_483_648, -9_223_372_036_854_775_808 ->
      Ok(NegativeInfinity)
    _, _, _ -> Ok(Finite(Interval(months:, days:, microseconds:)))
  }
}

fn is_finite_day(days: Int) -> Bool {
  days > int32_smallest && days < int32_largest
}

fn has_nonnegative_hours_minutes(hours: Int, minutes: Int) -> Bool {
  hours >= 0 && minutes >= 0
}

fn has_nonnegative_seconds(hours: Int, minutes: Int, seconds: Int) -> Bool {
  has_nonnegative_hours_minutes(hours, minutes) && seconds >= 0
}

fn has_nonnegative_components(
  hours: Int,
  minutes: Int,
  seconds: Int,
  nanoseconds: Int,
) -> Bool {
  has_nonnegative_seconds(hours, minutes, seconds) && nanoseconds >= 0
}

fn is_valid_time(
  hours: Int,
  minutes: Int,
  seconds: Int,
  nanoseconds: Int,
  microseconds: Int,
) -> Bool {
  has_nonnegative_components(hours, minutes, seconds, nanoseconds)
  && microseconds <= microseconds_per_day
}

fn has_maximum_date(months: Int, days: Int) -> Bool {
  months == int32_largest && days == int32_largest
}

fn is_positive_infinity(months: Int, days: Int, microseconds: Int) -> Bool {
  has_maximum_date(months, days) && microseconds == int64_largest
}

fn has_valid_date_parts(months: Int, days: Int) -> Bool {
  is_int32(months) && is_int32(days)
}

fn is_above_interval_minimum(
  months: Int,
  days: Int,
  microseconds: Int,
) -> Bool {
  has_valid_date_parts(months, days) && microseconds >= int64_smallest
}

fn is_valid_interval(months: Int, days: Int, microseconds: Int) -> Bool {
  is_above_interval_minimum(months, days, microseconds)
  && microseconds <= int64_largest
}
