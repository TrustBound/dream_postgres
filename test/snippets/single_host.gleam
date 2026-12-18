import dream_postgres/network.{type IpAddress, get_full_prefix_length}

/// True when a network of this address and prefix length is one host.
pub fn is_single_host(address: IpAddress, prefix_length: Int) -> Bool {
  prefix_length == get_full_prefix_length(address)
}
