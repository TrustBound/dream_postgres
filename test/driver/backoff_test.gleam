//// Proves the wait before a reconnect: the capped delay that a strategy
//// gets, the clamp of the strategy's wait, and the range of the default
//// strategy, full jitter.

import dream_postgres/config.{
  set_pool_size, set_reconnect_delays, set_reconnect_strategy,
}
import dream_postgres/pool.{start_pool, stop_pool}
import dream_postgres/reconnect.{
  type ReconnectStep, ReconnectStep, get_jitter_delay,
}
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/free_ports.{free_port}
import fixtures/server_pools.{config}
import gleam/erlang/process.{new_subject, receive, send}
import gleam/list.{map, repeat}
import gleam/result.{map_error, replace_error, try}
import gleam/string.{inspect}
import matchers/be_all_between.{be_all_between}

/// Exercises the exact retry steps observed by an application.
pub fn tests() -> TestSuite {
  describe("the wait before a reconnect", [
    group("gives the strategy", [
      check_cap(
        "the first delay as the capped delay of the first wait",
        100,
        10_000,
        0,
        100,
      ),
      check_cap(
        "the first delay doubled for each failed attempt",
        100,
        10_000,
        3,
        800,
      ),
      check_cap(
        "a capped delay no longer than the longest delay",
        100,
        10_000,
        10,
        10_000,
      ),
      check_cap(
        "a capped delay that doubles at most 30 times",
        1,
        1_000_000_000_000,
        100,
        1_073_741_824,
      ),
      check_cap("the number of failed attempts", 100, 10_000, 7, 10_000),
      check_wait("the previous wait", 250, 1000, 250),
    ]),
    group("keeps the strategy's wait", [
      check_wait("at most the longest delay", 1_000_000_000, 25, 25),
      check_wait("at least 0", -5, 25, 0),
    ]),
    full_jitter_tests(),
  ])
}

fn check_cap(name, first, longest, attempt, expected) {
  it(name, fn() {
    // Act
    let observed = read_retry(first, longest, attempt, 0)

    // Assert
    observed
    |> should
    |> be_ok
    |> be_equal(ReconnectStep(attempt, expected, 0))
    |> or_fail_with("Expected the retry count, capped delay and previous wait")
  })
}

fn check_wait(name, requested, longest, expected) {
  it(name, fn() {
    // Act
    let observed = read_retry(1, longest, 1, requested)

    // Assert
    observed
    |> should
    |> be_ok
    |> be_equal(ReconnectStep(1, 2, expected))
    |> or_fail_with("Expected the actual delay at the next callback")
  })
}

// Use a fresh loopback port without a listener. The callback sees the actual
// delay selected by the pool, independent of scheduler and network timing.
fn read_retry(first, longest, attempt, requested) {
  let steps = new_subject()
  let settings =
    config(free_port())
    |> set_pool_size(1)
    |> set_reconnect_delays(
      first_delay_milliseconds: first,
      longest_delay_milliseconds: longest,
    )
    |> set_reconnect_strategy(observe_retry(_, steps, attempt, requested))
  use pool <- try(start_pool(settings) |> map_error(inspect))
  let observed = receive(steps, 3000)
  stop_pool(pool)
  observed |> replace_error("Pool did not call the reconnect strategy")
}

fn observe_retry(step: ReconnectStep, steps, attempt, requested) {
  case step.attempt == attempt {
    True -> {
      send(steps, step)
      1000
    }
    False -> requested
  }
}

fn full_jitter_tests() {
  group("full jitter", [
    it("waits from 0 to the capped delay over many draws", fn() {
      // Arrange
      let step =
        ReconnectStep(
          attempt: 0,
          capped_delay_milliseconds: 100,
          previous_wait_milliseconds: 0,
        )

      // Act
      let draws = repeat(step, 10_000) |> map(get_jitter_delay)

      // Assert
      draws
      |> should
      |> be_all_between(lowest: 0, highest: 100)
      |> or_fail_with("Expected each wait from 0 to 100")
    }),
  ])
}
