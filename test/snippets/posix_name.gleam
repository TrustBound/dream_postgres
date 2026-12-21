import dream_postgres/posix.{
  type NotAnAtom, get_codes, get_name, reason_to_posix,
}
import gleam/dynamic.{type Dynamic}
import gleam/list.{contains}
import gleam/result.{map}

/// Report the operating system error name and whether OTP lists it.
pub fn format_os_reason(reason: Dynamic) -> Result(#(String, Bool), NotAnAtom) {
  use code <- map(reason_to_posix(reason))
  #(get_name(code), contains(get_codes(), code))
}
