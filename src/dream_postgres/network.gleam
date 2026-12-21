//// The Gleam values of PostgreSQL's network types: `inet`, `cidr`,
//// `macaddr` and `macaddr8`.

import gleam/int.{base_parse, parse, to_base16, to_string}
import gleam/list.{drop, first, fold, try_map}
import gleam/result.{replace_error, try}
import gleam/string.{contains, join, lowercase, pad_start, split, split_once}

/// An IP address. Each part of `Ipv4` is from 0 to 255, and each part of
/// `Ipv6` is from 0 to 65535.
pub type IpAddress {
  /// Holds the four octets of an IPv4 address in network order.
  Ipv4(Int, Int, Int, Int)
  /// Holds the eight 16-bit groups of an IPv6 address in network order.
  Ipv6(Int, Int, Int, Int, Int, Int, Int, Int)
}

/// An `inet` or a `cidr` value: an address and the length of its network
/// prefix. A plain address has the full length, 32 or 128.
pub type IpNetwork {
  /// Couples an address with its network prefix length.
  IpNetwork(address: IpAddress, prefix_length: Int)
}

/// A text that is not an IP address or network.
pub type NotAnIpNetwork {
  /// The address or prefix could not be read as an IP network.
  NotAnIpNetwork(text: String)
}

/// A MAC address of 6 bytes (`macaddr`) or 8 bytes (`macaddr8`). The type
/// is opaque, so each byte is always from 0 to 255.
pub opaque type MacAddress {
  MacAddress6(Int, Int, Int, Int, Int, Int)
  MacAddress8(Int, Int, Int, Int, Int, Int, Int, Int)
}

/// The MAC address 00:00:00:00:00:00, the placeholder of the MAC address
/// codec.
@internal
pub const placeholder_mac_address = MacAddress6(0, 0, 0, 0, 0, 0)

/// A value that is not a MAC address.
pub type NotAMacAddress {
  /// The supplied text or bytes could not be read as a MAC address.
  NotAMacAddress
}

/// Whether each part of a network is in range: the address parts, and a
/// prefix length of at most 32 (IPv4) or 128 (IPv6).
///
/// ### Format an address with and without its network prefix <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/network_address.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/network.{
///   type NotAnIpNetwork, ip_address_to_string, ip_network_to_string, is_valid,
///   parse_ip_network,
/// }
/// import gleam/result.{map}
///
/// /// Format an address with and without its network prefix.
/// pub fn format_network_address() -> Result(
///   #(Bool, String, String),
///   NotAnIpNetwork,
/// ) {
///   use network <- map(parse_ip_network("192.0.2.8/24"))
///   #(
///     is_valid(network),
///     ip_address_to_string(network.address),
///     ip_network_to_string(network),
///   )
/// }
/// ```
pub fn is_valid(network: IpNetwork) -> Bool {
  is_valid_ip_network(network)
}

/// The network of a text such as `10.0.0.0/8`, `::1` or `192.168.0.1`.
///
/// ### Format an address with and without its network prefix <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/network_address.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/network.{
///   type NotAnIpNetwork, ip_address_to_string, ip_network_to_string, is_valid,
///   parse_ip_network,
/// }
/// import gleam/result.{map}
///
/// /// Format an address with and without its network prefix.
/// pub fn format_network_address() -> Result(
///   #(Bool, String, String),
///   NotAnIpNetwork,
/// ) {
///   use network <- map(parse_ip_network("192.0.2.8/24"))
///   #(
///     is_valid(network),
///     ip_address_to_string(network.address),
///     ip_network_to_string(network),
///   )
/// }
/// ```
pub fn parse_ip_network(text: String) -> Result(IpNetwork, NotAnIpNetwork) {
  parse_network(text) |> replace_error(NotAnIpNetwork(text))
}

/// The text of a network, as PostgreSQL writes an `inet` value: the
/// address alone when the prefix is the full length.
///
/// ### Format an address with and without its network prefix <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/network_address.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/network.{
///   type NotAnIpNetwork, ip_address_to_string, ip_network_to_string, is_valid,
///   parse_ip_network,
/// }
/// import gleam/result.{map}
///
/// /// Format an address with and without its network prefix.
/// pub fn format_network_address() -> Result(
///   #(Bool, String, String),
///   NotAnIpNetwork,
/// ) {
///   use network <- map(parse_ip_network("192.0.2.8/24"))
///   #(
///     is_valid(network),
///     ip_address_to_string(network.address),
///     ip_network_to_string(network),
///   )
/// }
/// ```
pub fn ip_network_to_string(value: IpNetwork) -> String {
  let address = ip_address_to_string(value.address)
  case value.prefix_length == get_full_prefix_length(value.address) {
    True -> address
    False -> address <> "/" <> to_string(value.prefix_length)
  }
}

/// The text of an IP address, as PostgreSQL's `host` function writes it:
/// `192.168.0.1`, or `2001:db8::1` with the longest run of zero parts as
/// `::`. An IPv6 address that holds an IPv4 address ends in it:
/// `::ffff:1.2.3.4`.
///
/// ### Format an address with and without its network prefix <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/network_address.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/network.{
///   type NotAnIpNetwork, ip_address_to_string, ip_network_to_string, is_valid,
///   parse_ip_network,
/// }
/// import gleam/result.{map}
///
/// /// Format an address with and without its network prefix.
/// pub fn format_network_address() -> Result(
///   #(Bool, String, String),
///   NotAnIpNetwork,
/// ) {
///   use network <- map(parse_ip_network("192.0.2.8/24"))
///   #(
///     is_valid(network),
///     ip_address_to_string(network.address),
///     ip_network_to_string(network),
///   )
/// }
/// ```
pub fn ip_address_to_string(address: IpAddress) -> String {
  case address {
    Ipv4(a, b, c, d) -> join(list.map([a, b, c, d], to_string), ".")
    Ipv6(a, b, c, d, e, f, g, h) -> format_ipv6_text([a, b, c, d, e, f, g, h])
  }
}

/// Gets the length of a full prefix for an address.
///
/// Returns 32 for IPv4 and 128 for IPv6. A network with this prefix length
/// is one host.
///
/// ### Tell whether a network is one host <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/single_host.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/network.{type IpAddress, get_full_prefix_length}
///
/// /// True when a network of this address and prefix length is one host.
/// pub fn is_single_host(address: IpAddress, prefix_length: Int) -> Bool {
///   prefix_length == get_full_prefix_length(address)
/// }
/// ```
pub fn get_full_prefix_length(address: IpAddress) -> Int {
  case address {
    Ipv4(..) -> 32
    Ipv6(..) -> 128
  }
}

/// The MAC address of 6 or 8 bytes.
///
/// ### Round-trip a local MAC address through its wire representation <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/device_address.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/network.{
///   type NotAMacAddress, bit_array_to_mac_address, mac_address_to_bit_array,
///   mac_address_to_string, parse_mac_address,
/// }
/// import gleam/result.{map, try}
///
/// /// Round-trip a local MAC address through its wire representation.
/// pub fn format_device_address() -> Result(String, NotAMacAddress) {
///   use device <- try(parse_mac_address("02:00:00:00:00:01"))
///   mac_address_to_bit_array(device)
///   |> bit_array_to_mac_address
///   |> map(mac_address_to_string)
/// }
/// ```
pub fn bit_array_to_mac_address(
  bytes: BitArray,
) -> Result(MacAddress, NotAMacAddress) {
  case bytes {
    <<a, b, c, d, e, f>> -> Ok(MacAddress6(a, b, c, d, e, f))
    <<a, b, c, d, e, f, g, h>> -> Ok(MacAddress8(a, b, c, d, e, f, g, h))
    _ -> Error(NotAMacAddress)
  }
}

/// The 6 or 8 bytes of a MAC address.
///
/// ### Round-trip a local MAC address through its wire representation <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/device_address.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/network.{
///   type NotAMacAddress, bit_array_to_mac_address, mac_address_to_bit_array,
///   mac_address_to_string, parse_mac_address,
/// }
/// import gleam/result.{map, try}
///
/// /// Round-trip a local MAC address through its wire representation.
/// pub fn format_device_address() -> Result(String, NotAMacAddress) {
///   use device <- try(parse_mac_address("02:00:00:00:00:01"))
///   mac_address_to_bit_array(device)
///   |> bit_array_to_mac_address
///   |> map(mac_address_to_string)
/// }
/// ```
pub fn mac_address_to_bit_array(value: MacAddress) -> BitArray {
  case value {
    MacAddress6(a, b, c, d, e, f) -> <<a, b, c, d, e, f>>
    MacAddress8(a, b, c, d, e, f, g, h) -> <<a, b, c, d, e, f, g, h>>
  }
}

/// The MAC address of a text such as `08:00:2b:01:02:03` or
/// `08-00-2b-01-02-03-04-05`.
///
/// ### Round-trip a local MAC address through its wire representation <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/device_address.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/network.{
///   type NotAMacAddress, bit_array_to_mac_address, mac_address_to_bit_array,
///   mac_address_to_string, parse_mac_address,
/// }
/// import gleam/result.{map, try}
///
/// /// Round-trip a local MAC address through its wire representation.
/// pub fn format_device_address() -> Result(String, NotAMacAddress) {
///   use device <- try(parse_mac_address("02:00:00:00:00:01"))
///   mac_address_to_bit_array(device)
///   |> bit_array_to_mac_address
///   |> map(mac_address_to_string)
/// }
/// ```
pub fn parse_mac_address(text: String) -> Result(MacAddress, NotAMacAddress) {
  let separator = case contains(text, "-") {
    True -> "-"
    False -> ":"
  }
  split(text, separator)
  |> try_map(serialize_hex_byte)
  |> replace_error(NotAMacAddress)
  |> try(serialize_address_bytes)
}

/// The text of a MAC address, as PostgreSQL writes it: `08:00:2b:01:02:03`.
///
/// ### Round-trip a local MAC address through its wire representation <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/device_address.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/network.{
///   type NotAMacAddress, bit_array_to_mac_address, mac_address_to_bit_array,
///   mac_address_to_string, parse_mac_address,
/// }
/// import gleam/result.{map, try}
///
/// /// Round-trip a local MAC address through its wire representation.
/// pub fn format_device_address() -> Result(String, NotAMacAddress) {
///   use device <- try(parse_mac_address("02:00:00:00:00:01"))
///   mac_address_to_bit_array(device)
///   |> bit_array_to_mac_address
///   |> map(mac_address_to_string)
/// }
/// ```
pub fn mac_address_to_string(value: MacAddress) -> String {
  get_bytes(mac_address_to_bit_array(value))
  |> list.map(format_hex_text)
  |> join(":")
}

// PostgreSQL's inet takes no zone index (`fe80::1%eth0`), and OTP's
// parser does, so a `%` is refused here.
fn parse_network(text: String) -> Result(IpNetwork, Nil) {
  case contains(text, "%") {
    True -> Error(Nil)
    False -> parse_network_text(text)
  }
}

fn parse_network_text(text: String) -> Result(IpNetwork, Nil) {
  case split_once(text, "/") {
    Ok(#(address_text, length_text)) -> {
      use address <- try(parse_address(address_text))
      use length <- try(parse(length_text))
      validate_network(
        IpNetwork(address: address, prefix_length: length),
        length_text,
      )
    }
    Error(Nil) ->
      parse_address(text)
      |> result.map(create_network)
  }
}

fn validate_network(
  network: IpNetwork,
  length_text: String,
) -> Result(IpNetwork, Nil) {
  case is_valid_network(network, length_text) {
    True -> Ok(network)
    False -> Error(Nil)
  }
}

@external(erlang, "dream_postgres_network_ffi", "parse_address")
fn parse_address(text: String) -> Result(IpAddress, Nil)

fn is_valid_ip_network(value: IpNetwork) -> Bool {
  case value.address {
    Ipv4(a, b, c, d) ->
      list.all([a, b, c, d], is_in_range(_, 0, 255))
      && is_in_range(value.prefix_length, 0, 32)
    Ipv6(a, b, c, d, e, f, g, h) ->
      list.all([a, b, c, d, e, f, g, h], is_in_range(_, 0, 65_535))
      && is_in_range(value.prefix_length, 0, 128)
  }
}

fn is_in_range(value: Int, lowest: Int, highest: Int) -> Bool {
  value >= lowest && value <= highest
}

// The text that PostgreSQL gives for an IPv6 address. The longest run of
// two or more zero parts, the first one of two runs of the same length,
// becomes `::`. When the run is the first 6 parts, or the first 5 parts
// before a part `ffff`, the last 2 parts are an IPv4 address.
fn format_ipv6_text(parts: List(Int)) -> String {
  let #(start, length) = find_longest_zero_run(parts, 0, #(0, 0), #(0, 0))
  let ipv4_end = has_ipv4_prefix(start, length, parts)
  let text = format_ipv6_parts_text(parts, 0, start, length, ipv4_end, "")
  case has_trailing_run(length, start) {
    True -> text <> ":"
    False -> text
  }
}

// The start and the length of the longest run of zero parts, from `index`
// on. `best` and `current` are the runs that the parts before gave. A run
// of 1 part does not count.
fn find_longest_zero_run(
  parts: List(Int),
  index: Int,
  best: #(Int, Int),
  current: #(Int, Int),
) -> #(Int, Int) {
  case parts {
    [] -> get_compressible_run(get_longer_run(best, current))
    [0, ..rest] ->
      find_longest_zero_run(
        rest,
        index + 1,
        best,
        create_extended_run(current, index),
      )
    [_, ..rest] ->
      find_longest_zero_run(rest, index + 1, get_longer_run(best, current), #(
        0,
        0,
      ))
  }
}

fn get_compressible_run(run: #(Int, Int)) -> #(Int, Int) {
  case run.1 >= 2 {
    True -> run
    False -> #(0, 0)
  }
}

fn create_extended_run(current: #(Int, Int), index: Int) -> #(Int, Int) {
  case current.1 {
    0 -> #(index, 1)
    length -> #(current.0, length + 1)
  }
}

fn get_longer_run(best: #(Int, Int), current: #(Int, Int)) -> #(Int, Int) {
  case current.1 > best.1 {
    True -> current
    False -> best
  }
}

fn run_colon(text: String, at_start: Bool) -> String {
  case at_start {
    True -> text <> ":"
    False -> text
  }
}

fn get_part_separator(index: Int) -> String {
  case index {
    0 -> ""
    _ -> ":"
  }
}

fn format_ipv6_parts_text(
  parts: List(Int),
  index: Int,
  start: Int,
  length: Int,
  ipv4_end: Bool,
  text: String,
) -> String {
  case parts {
    [] -> text
    [_, ..rest] if index >= start && index < start + length ->
      format_ipv6_parts_text(
        rest,
        index + 1,
        start,
        length,
        ipv4_end,
        run_colon(text, index == start),
      )
    [high, low] if index == 6 && ipv4_end ->
      text
      <> ":"
      <> join(
        list.map([high / 256, high % 256, low / 256, low % 256], to_string),
        ".",
      )
    [part, ..rest] ->
      format_next_part(text, index, part, rest, start, length, ipv4_end)
  }
}

fn serialize_hex_byte(text: String) -> Result(Int, Nil) {
  use byte <- try(base_parse(text, 16))
  case lowercase(text) == format_hex_text(byte) {
    True -> Ok(byte)
    False -> Error(Nil)
  }
}

fn format_hex_text(byte: Int) -> String {
  to_base16(byte)
  |> lowercase
  |> pad_start(to: 2, with: "0")
}

fn get_bytes(bytes: BitArray) -> List(Int) {
  case bytes {
    <<byte, rest:bytes>> -> [byte, ..get_bytes(rest)]
    _ -> []
  }
}

fn append_byte(all, byte) {
  <<all:bits, byte>>
}

fn serialize_address_bytes(bytes) {
  fold(bytes, <<>>, append_byte)
  |> bit_array_to_mac_address
}

fn create_network(address) {
  IpNetwork(address: address, prefix_length: get_full_prefix_length(address))
}

fn is_valid_network(network: IpNetwork, length_text: String) -> Bool {
  to_string(network.prefix_length) == length_text
  && is_valid_ip_network(network)
}

fn has_embedded_ipv4_suffix(length: Int, parts: List(Int)) -> Bool {
  length == 5 && drop(parts, 5) |> first == Ok(0xffff)
}

fn has_ipv4_run(length: Int, parts: List(Int)) -> Bool {
  length == 6 || { has_embedded_ipv4_suffix(length, parts) }
}

fn has_trailing_run(length: Int, start: Int) -> Bool {
  length > 0 && start + length == 8
}

fn format_next_part(
  text: String,
  index: Int,
  part: Int,
  rest: List(Int),
  start: Int,
  length: Int,
  ipv4_end: Bool,
) {
  let text = text <> get_part_separator(index) <> lowercase(to_base16(part))
  format_ipv6_parts_text(rest, index + 1, start, length, ipv4_end, text)
}

fn has_ipv4_prefix(start: Int, length: Int, parts: List(Int)) -> Bool {
  start == 0 && has_ipv4_run(length, parts)
}
