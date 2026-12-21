//// The reconnect backoff of the config: the default strategy, and a
//// strategy the app gives.

import dream_postgres/config.{
  set_pool_size, set_reconnect_delays, set_reconnect_strategy,
}
import dream_postgres/reconnect.{ReconnectStep, get_jitter_delay}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/free_ports.{free_port}
import fixtures/server_pools
import gleam/erlang/process.{new_subject, send}
import matchers/receive_message.{receive_message}
import matchers/run_on_started_pool.{run_on_started_pool}
import snippets/retry_delay.{get_retry_delay}

pub fn tests() -> TestSuite {
  describe("reconnect backoff", [
    it("a zero wait when the retry cap is zero", fn() {
      // Act
      let value = get_retry_delay(0)

      // Assert
      value
      |> should
      |> be_equal(0)
      |> or_fail_with("Expected a zero wait when the retry cap is zero")
    }),
    it("full jitter waits no time when the capped delay is 0", fn() {
      // Act
      let actual_value =
        ReconnectStep(
          attempt: 1,
          capped_delay_milliseconds: 0,
          previous_wait_milliseconds: 0,
        )
        |> get_jitter_delay

      // Assert
      actual_value
      |> should
      |> be_equal(0)
      |> or_fail_with("Expected a wait of 0 for a capped delay of 0")
    }),
    it("calls the app's strategy for the first wait", fn() {
      // Arrange
      let steps = new_subject()

      // Act
      let actual_value =
        server_pools.config(free_port())
        |> set_pool_size(1)
        |> set_reconnect_delays(
          first_delay_milliseconds: 5,
          longest_delay_milliseconds: 40,
        )
        |> set_reconnect_strategy(fn(step) {
          send(steps, step)
          0
        })
        |> should
        |> run_on_started_pool(fn(_connection) { Nil })

      // Assert
      actual_value
      |> receive_message(steps, within: 2000)
      |> be_equal(ReconnectStep(
        attempt: 0,
        capped_delay_milliseconds: 5,
        previous_wait_milliseconds: 0,
      ))
      |> or_fail_with(
        "Expected the strategy to get the first wait with a delay of 5 ms",
      )
    }),
  ])
}
