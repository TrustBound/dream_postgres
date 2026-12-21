//// Format an address with and without its network prefix.

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import snippets/device_address.{format_device_address}
import snippets/network_address.{format_network_address}

pub fn tests() -> TestSuite {
  describe("network", [
    it("format an address with and without its network prefix", fn() {
      // Act
      let actual = format_network_address()

      // Assert
      actual
      |> should
      |> be_equal(Ok(#(True, "192.0.2.8", "192.0.2.8/24")))
      |> or_fail_with(
        "Expected format an address with and without its network prefix",
      )
    }),
    it("keeps the same six bytes in a MAC address", fn() {
      // Act
      let address = format_device_address()

      // Assert
      address
      |> should
      |> be_equal(Ok("02:00:00:00:00:01"))
      |> or_fail_with("Expected all six octets in order")
    }),
  ])
}
