//// Observe the initial login through the public pool event subscriber.

import dream_postgres/config.{Connected, set_pool_events, set_pool_size}
import dream_postgres/pool.{start_pool, stop_pool}
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import driver/servers.{first_driver_server}
import fixtures/server_pools.{config}
import gleam/erlang/process.{new_subject, receive}
import gleam/result.{map_error, replace_error, try}
import gleam/string.{inspect}

/// No checkout can produce a Waiting event before the first login.
pub fn tests() -> TestSuite {
  describe("the events of a connection process", [
    it("tells Connected first, once the process logged in", fn() {
      // Act
      let first = read_first_event()
      // Assert
      first
      |> should
      |> be_ok
      |> be_equal(Connected(0))
      |> or_fail_with("Expected Connected for the first slot")
    }),
  ])
}

fn read_first_event() {
  let events = new_subject()
  use pool <- try(
    config(first_driver_server.port)
    |> set_pool_size(1)
    |> set_pool_events(events)
    |> start_pool
    |> map_error(inspect),
  )
  let first = receive(events, 2000) |> replace_error("No connection event")
  stop_pool(pool)
  first
}
