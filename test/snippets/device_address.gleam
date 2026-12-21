import dream_postgres/network.{
  type NotAMacAddress, bit_array_to_mac_address, mac_address_to_bit_array,
  mac_address_to_string, parse_mac_address,
}
import gleam/result.{map, try}

/// Round-trip a local MAC address through its wire representation.
pub fn format_device_address() -> Result(String, NotAMacAddress) {
  use device <- try(parse_mac_address("02:00:00:00:00:01"))
  mac_address_to_bit_array(device)
  |> bit_array_to_mac_address
  |> map(mac_address_to_string)
}
