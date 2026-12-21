//// The codecs of `inet`, `cidr`, `macaddr` and `macaddr8`, in PostgreSQL's
//// binary formats:
//// - `inet`, `cidr`: the family (2 for IPv4, 3 for IPv6), the prefix
////   length, 1 for `cidr` or 0, the address length, then the address.
//// - `macaddr`, `macaddr8`: the 6 or 8 bytes.

import dream_postgres/internal/codec/value_reading.{
  type DecodeIssue, type TypeLookup, create_size_error, is_base,
  serialize_binary_bytes,
}
import dream_postgres/network.{
  type IpAddress, type IpNetwork, type MacAddress, IpNetwork, Ipv4, Ipv6,
  NotAMacAddress, bit_array_to_mac_address, ip_network_to_string, is_valid,
  mac_address_to_bit_array, mac_address_to_string,
}
import dream_postgres/raw.{type Cell, type TypeDescription, Binary}
import gleam/bit_array.{byte_size}
import gleam/int.{bitwise_and, bitwise_shift_left}
import gleam/list.{fold}
import gleam/result.{try}

// --- inet and cidr ------------------------------------------------------------

pub fn is_ip_network_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["inet", "cidr"])
}

pub fn serialize_ip_network(
  value: IpNetwork,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  let is_cidr = description.name == "cidr"
  use Nil <- try(case is_valid(value) {
    True -> Ok(Nil)
    False -> Error(ip_network_to_string(value) <> " is not a valid network")
  })
  use Nil <- try(validate_cidr_bits(is_cidr, value))
  let cidr_flag = get_cidr_flag(is_cidr)
  let #(family, address) = serialize_address_bytes(value.address)
  Ok(
    Binary(<<
      family,
      value.prefix_length,
      cidr_flag,
      { byte_size(address) },
      address:bits,
    >>),
  )
}

pub fn deserialize_ip_network(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(IpNetwork, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  deserialize_address_bytes(bytes, description)
}

// --- macaddr and macaddr8 -----------------------------------------------------

pub fn is_mac_address_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["macaddr", "macaddr8"])
}

// A 6-byte address fits both types: PostgreSQL makes a macaddr8 of it. An
// 8-byte address does not fit macaddr.
pub fn serialize_mac_address(
  value: MacAddress,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  let bytes = mac_address_to_bit_array(value)
  case description.name, byte_size(bytes) {
    "macaddr", 8 ->
      Error(mac_address_to_string(value) <> " has 8 bytes, and macaddr holds 6")
    _, _ -> Ok(Binary(bytes))
  }
}

pub fn deserialize_mac_address(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(MacAddress, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  case bit_array_to_mac_address(bytes) {
    Ok(address) -> Ok(address)
    Error(NotAMacAddress) -> Error(create_size_error(description, bytes))
  }
}

fn serialize_address_bytes(address: IpAddress) -> #(Int, BitArray) {
  case address {
    Ipv4(a, b, c, d) -> #(2, <<a, b, c, d>>)
    Ipv6(a, b, c, d, e, f, g, h) -> #(3, <<
      a:size(16),
      b:size(16),
      c:size(16),
      d:size(16),
      e:size(16),
      f:size(16),
      g:size(16),
      h:size(16),
    >>)
  }
}

fn has_host_bits(value: IpNetwork) -> Bool {
  let #(total_bits, number) = case value.address {
    Ipv4(a, b, c, d) -> #(32, fold([a, b, c, d], 0, apply_byte_shift(8)))
    Ipv6(a, b, c, d, e, f, g, h) -> #(
      128,
      fold([a, b, c, d, e, f, g, h], 0, apply_byte_shift(16)),
    )
  }
  let host_bits = total_bits - value.prefix_length
  bitwise_and(number, bitwise_shift_left(1, host_bits) - 1) != 0
}

fn apply_byte_shift(width: Int) -> fn(Int, Int) -> Int {
  fn(number, part) { append_part(number, part, width) }
}

fn append_part(number, part, width) {
  bitwise_shift_left(number, width) + part
}

fn has_invalid_cidr_bits(is_cidr: Bool, value: IpNetwork) -> Bool {
  is_cidr && has_host_bits(value)
}

fn validate_cidr_bits(is_cidr: Bool, value: IpNetwork) {
  case has_invalid_cidr_bits(is_cidr, value) {
    True ->
      Error(
        ip_network_to_string(value)
        <> " has bits set right of its prefix, which cidr does not take",
      )
    False -> Ok(Nil)
  }
}

fn get_cidr_flag(is_cidr: Bool) {
  case is_cidr {
    True -> 1
    False -> 0
  }
}

fn deserialize_address_bytes(bytes: BitArray, description: TypeDescription) {
  case bytes {
    <<2, prefix_length, _cidr, 4, a, b, c, d>> ->
      Ok(IpNetwork(Ipv4(a, b, c, d), prefix_length))
    <<
      3,
      prefix_length,
      _cidr,
      16,
      a:size(16),
      b:size(16),
      c:size(16),
      d:size(16),
      e:size(16),
      f:size(16),
      g:size(16),
      h:size(16),
    >> -> Ok(IpNetwork(Ipv6(a, b, c, d, e, f, g, h), prefix_length))
    _ -> Error(create_size_error(description, bytes))
  }
}
