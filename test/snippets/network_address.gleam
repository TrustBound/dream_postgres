import dream_postgres/network.{
  type NotAnIpNetwork, ip_address_to_string, ip_network_to_string, is_valid,
  parse_ip_network,
}
import gleam/result.{map}

/// Format an address with and without its network prefix.
pub fn format_network_address() -> Result(
  #(Bool, String, String),
  NotAnIpNetwork,
) {
  use network <- map(parse_ip_network("192.0.2.8/24"))
  #(
    is_valid(network),
    ip_address_to_string(network.address),
    ip_network_to_string(network),
  )
}
