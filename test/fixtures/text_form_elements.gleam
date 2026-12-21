//// The texts that the text form tests give `range_to_string` and the IP
//// address probes: a date that can be infinite, and the address of a
//// network.

import dream_postgres/network.{type IpNetwork, ip_address_to_string}
import dream_postgres/time.{
  type MaybeInfinite, Finite, NegativeInfinity, PositiveInfinity,
}
import gleam/int.{to_string}
import gleam/string.{pad_start}
import gleam/time/calendar.{type Date, month_to_int}

/// The text of a date, as PostgreSQL writes it in the `ISO` date style:
/// `2024-01-05`, `infinity` or `-infinity`.
pub fn infinite_date_text(value: MaybeInfinite(Date)) -> String {
  case value {
    Finite(date) ->
      padded(date.year, 4)
      <> "-"
      <> padded(month_to_int(date.month), 2)
      <> "-"
      <> padded(date.day, 2)
    PositiveInfinity -> "infinity"
    NegativeInfinity -> "-infinity"
  }
}

/// The text of a network's address alone.
pub fn network_address_text(value: IpNetwork) -> String {
  ip_address_to_string(value.address)
}

fn padded(value: Int, width: Int) -> String {
  pad_start(to_string(value), to: width, with: "0")
}
