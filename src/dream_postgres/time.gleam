//// The Gleam values of PostgreSQL's time types that `gleam_time` does not
//// have. Dates, times of day and timestamps use `gleam_time`'s own types.

import gleam/int.{absolute_value, to_string}
import gleam/string.{drop_end, ends_with, pad_start}
import gleam/time/calendar.{type TimeOfDay}

/// An `interval`, as PostgreSQL stores it: months, days and microseconds,
/// each kept apart. A month has no fixed number of days and a day has no
/// fixed number of seconds (time zones), so the three parts do not fold
/// into one duration.
pub type Interval {
  Interval(months: Int, days: Int, microseconds: Int)
}

/// A `timetz`: a time of day and its offset from UTC, in seconds east of
/// UTC. `+02:00` is an offset of 7200.
pub type TimeWithOffset {
  TimeWithOffset(time: TimeOfDay, offset_seconds: Int)
}

/// A date or a timestamp that can be infinite. PostgreSQL stores
/// `infinity` and `-infinity` in `date`, `timestamp` and `timestamptz`.
pub type MaybeInfinite(a) {
  Finite(value: a)
  PositiveInfinity
  NegativeInfinity
}

/// The text of an interval, as PostgreSQL writes it in its default
/// `IntervalStyle`, `postgres`: `1 year 2 mons 3 days 01:02:03.000004`.
/// Twelve months are a year. A part after a negative part has its own
/// sign, so `-1 days +03:00:00` is a day back and three hours on.
pub fn interval_to_string(interval: Interval) -> String {
  let Interval(months:, days:, microseconds:) = interval
  let #(text, after_negative) =
    #("", False)
    |> add_interval_part(months / 12, "year")
    |> add_interval_part(months % 12, "mon")
    |> add_interval_part(days, "day")
  case has_only_date_parts(microseconds, text) {
    True -> text
    False ->
      text
      <> get_part_space(text)
      <> get_clock_sign(microseconds, after_negative)
      <> format_clock_text(absolute_value(microseconds))
  }
}

// A part of an interval that is not zero, after the text so far. The
// second value says whether the last part written was negative.
fn add_interval_part(
  written: #(String, Bool),
  value: Int,
  unit: String,
) -> #(String, Bool) {
  let #(text, after_negative) = written
  case value {
    0 -> written
    _ -> #(
      text
        <> get_part_space(text)
        <> format_plus_after_negative(value, after_negative)
        <> to_string(value)
        <> " "
        <> unit
        <> get_plural_ending(value),
      value < 0,
    )
  }
}

fn get_part_space(text: String) -> String {
  case text {
    "" -> ""
    _ -> " "
  }
}

fn format_plus_after_negative(value: Int, after_negative: Bool) -> String {
  case has_plus_sign(after_negative, value) {
    True -> "+"
    False -> ""
  }
}

fn get_plural_ending(value: Int) -> String {
  case value {
    1 -> ""
    _ -> "s"
  }
}

fn get_clock_sign(microseconds: Int, after_negative: Bool) -> String {
  case microseconds < 0, after_negative {
    True, _ -> "-"
    False, True -> "+"
    False, False -> ""
  }
}

fn format_clock_text(microseconds: Int) -> String {
  let hours = microseconds / 3_600_000_000
  let minutes = microseconds / 60_000_000 % 60
  let seconds = microseconds / 1_000_000 % 60
  format_two_digits(hours)
  <> ":"
  <> format_two_digits(minutes)
  <> ":"
  <> format_two_digits(seconds)
  <> format_fraction_text(microseconds % 1_000_000)
}

fn format_two_digits(value: Int) -> String {
  pad_start(to_string(value), to: 2, with: "0")
}

// The microseconds of a second, without the zeros at the end.
fn format_fraction_text(microseconds: Int) -> String {
  case microseconds {
    0 -> ""
    _ ->
      "."
      <> trim_trailing_zeros(pad_start(
        to_string(microseconds),
        to: 6,
        with: "0",
      ))
  }
}

fn trim_trailing_zeros(digits: String) -> String {
  case ends_with(digits, "0") {
    True -> trim_trailing_zeros(drop_end(digits, 1))
    False -> digits
  }
}

fn has_only_date_parts(microseconds: Int, text: String) -> Bool {
  microseconds == 0 && text != ""
}

fn has_plus_sign(after_negative: Bool, value: Int) -> Bool {
  after_negative && value > 0
}
