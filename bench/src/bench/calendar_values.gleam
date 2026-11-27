//// The calendar forms of the date, time and timestamp values of the
//// workload, for both stacks.

import gleam/int.{to_string}
import gleam/string.{pad_start}
import gleam/time/calendar.{
  type Date, type TimeOfDay, TimeOfDay, month_to_int, utc_offset,
}
import gleam/time/timestamp.{
  type Timestamp, from_unix_seconds, from_unix_seconds_and_nanoseconds,
  to_calendar,
}

const microseconds_in_a_second = 1_000_000

const seconds_in_a_day = 86_400

/// The date of a day number.
///
/// ## Parameters
///
/// - `days_since_epoch`: the days since 1970-01-01
///
/// ## Returns
///
/// The date.
pub fn date_of_days(days_since_epoch: Int) -> Date {
  let #(date, _time) =
    from_unix_seconds(days_since_epoch * seconds_in_a_day)
    |> to_calendar(utc_offset)
  date
}

/// The time of day of a count of microseconds since midnight.
///
/// ## Parameters
///
/// - `microseconds_since_midnight`: the microseconds, from 0 to one day
///
/// ## Returns
///
/// The time of day.
pub fn time_of_microseconds(microseconds_since_midnight: Int) -> TimeOfDay {
  let seconds = microseconds_since_midnight / microseconds_in_a_second
  TimeOfDay(
    hours: seconds / 3600,
    minutes: seconds % 3600 / 60,
    seconds: seconds % 60,
    nanoseconds: microseconds_since_midnight % microseconds_in_a_second * 1000,
  )
}

/// The timestamp of a count of microseconds since the epoch.
///
/// ## Parameters
///
/// - `microseconds_since_epoch`: the microseconds since 1970-01-01 UTC, 0
///   or more
///
/// ## Returns
///
/// The timestamp.
pub fn timestamp_of_microseconds(microseconds_since_epoch: Int) -> Timestamp {
  from_unix_seconds_and_nanoseconds(
    microseconds_since_epoch / microseconds_in_a_second,
    microseconds_since_epoch % microseconds_in_a_second * 1000,
  )
}

/// The PostgreSQL text form of a date, for example `2025-03-07`.
///
/// ## Parameters
///
/// - `date`: the date
///
/// ## Returns
///
/// The text.
pub fn date_text(date: Date) -> String {
  pad(date.year, 4)
  <> "-"
  <> pad(month_to_int(date.month), 2)
  <> "-"
  <> pad(date.day, 2)
}

/// The PostgreSQL text form of a time of day, for example
/// `09:05:03.000120`.
///
/// ## Parameters
///
/// - `time`: the time of day
///
/// ## Returns
///
/// The text, with microseconds.
pub fn time_text(time: TimeOfDay) -> String {
  pad(time.hours, 2)
  <> ":"
  <> pad(time.minutes, 2)
  <> ":"
  <> pad(time.seconds, 2)
  <> "."
  <> pad(time.nanoseconds / 1000, 6)
}

/// The PostgreSQL text form of a timestamp in UTC, for example
/// `2025-03-07 09:05:03.000120`.
///
/// ## Parameters
///
/// - `microseconds_since_epoch`: the microseconds since 1970-01-01 UTC
///
/// ## Returns
///
/// The text, with no time zone.
pub fn timestamp_text(microseconds_since_epoch: Int) -> String {
  let #(date, time) =
    timestamp_of_microseconds(microseconds_since_epoch)
    |> to_calendar(utc_offset)
  date_text(date) <> " " <> time_text(time)
}

fn pad(number: Int, width: Int) -> String {
  to_string(number) |> pad_start(width, "0")
}
