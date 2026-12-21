//// The real catalog lookup and the pool health check use fixed SQL.
//// A peer observes the request before sending an invalid reply or closing.

import dream_postgres/codec.{int}
import dream_postgres/config.{
  Connected, Replacing, set_health_check_interval, set_pool_events,
  set_pool_size,
}
import dream_postgres/error.{
  BindComplete, ClosedByServer, ConnectionLost, UnexpectedCatalogAnswer,
  UnexpectedIdleMessage, UnreadableCatalog,
}
import dream_postgres/pool.{start_pool, stop_pool}
import dream_postgres/query.{one, query, run_sql}
import dream_postgres/row.{single}
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import driver/proxy.{
  CheckHealth, CloseHealth, ClosePortal, Portal, finish_script, start_proxy,
  start_script, stop_proxy,
}
import driver/servers.{first_driver_server}
import fixtures/catalog_peer.{interrupt_lookup, rejected_lookup}
import fixtures/protocol_peer.{refusal}
import fixtures/server_pools.{config}
import gleam/erlang/process.{new_subject, receive}
import gleam/result.{map_error, try}
import gleam/string.{inspect}

/// The outcome must be visible to the caller or to the pool subscriber.
pub fn tests() -> TestSuite {
  describe("the fixed statements of a proxied connection", [
    it("rejects COPY instead of a built-in type table", fn() {
      // Arrange
      let response =
        Portal(<<
          "1",
          4:32,
          "2",
          4:32,
          "n",
          4:32,
          "H",
          7:32,
          0,
          0:16,
          "c",
          4:32,
          "C",
          11:32,
          "COPY 0":utf8,
          0,
          "Z",
          5:32,
          "I",
        >>)
      // Act
      let answer = rejected_lookup(23, response)
      // Assert
      answer
      |> should
      |> be_ok
      |> be_equal(UnreadableCatalog(UnexpectedCatalogAnswer))
      |> or_fail_with("Expected a rejected catalog answer")
    }),
    it("replaces a member on a refused health check", fn() {
      // Arrange
      let response = CheckHealth(<<{ refusal() }:bits, "Z", 5:32, "I">>)
      // Act
      let result = check_replacement(response)
      // Assert
      result
      |> should
      |> be_equal(Ok(42))
      |> or_fail_with("Expected a usable replacement after refusal")
    }),
    it("replaces a member when a health check receives two answers", fn() {
      // Arrange
      let response =
        CheckHealth(<<
          "C",
          13:32,
          "SELECT 1",
          0,
          { refusal() }:bits,
          "Z",
          5:32,
          "I",
        >>)
      // Act
      let result = check_replacement(response)
      // Assert
      result
      |> should
      |> be_equal(Ok(42))
      |> or_fail_with(
        "Expected a new member after a result followed by refusal",
      )
    }),
    it("retains the idle protocol failure before a catalog lookup", fn() {
      // Act
      let result = interrupt_lookup()
      // Assert
      result
      |> should
      |> be_ok
      |> be_equal(UnexpectedIdleMessage(BindComplete))
      |> or_fail_with("Expected the first failure before the catalog request")
    }),
    it("reports a socket close during a built-in type lookup", fn() {
      // Act
      let result = rejected_lookup(23, ClosePortal)
      // Assert
      result
      |> should
      |> be_ok
      |> be_equal(ConnectionLost(ClosedByServer))
      |> or_fail_with("Expected loss during the catalog query")
    }),
    it("replaces a member when the socket closes during a health check", fn() {
      // Act
      let result = check_replacement(CloseHealth)
      // Assert
      result
      |> should
      |> be_equal(Ok(42))
      |> or_fail_with("Expected a new member after the socket closed")
    }),
  ])
}

fn check_replacement(response) {
  use #(port, proxy) <- try(start_proxy(first_driver_server.port))
  let result = open_member(port, proxy, response)
  stop_proxy(proxy)
  result
}

fn open_member(port, proxy, response) {
  let events = new_subject()
  use pool <- try(
    config(port)
    |> set_pool_size(1)
    |> set_pool_events(events)
    |> set_health_check_interval(150)
    |> start_pool
    |> map_error(inspect),
  )
  let result = break_check(pool, proxy, response, events)
  stop_pool(pool)
  result
}

fn break_check(pool, proxy, response, events) {
  use Nil <- try(run_sql("SELECT 17", pool) |> map_error(inspect))
  let script = start_script(proxy, [response])
  use Nil <- try(finish_script(script))
  use Nil <- try(wait_for_replacement(events, False, 24))
  one(query("SELECT 42"), single(int), pool) |> map_error(inspect)
}

fn wait_for_replacement(events, replacing, remaining) {
  case receive(events, 1500), replacing {
    Ok(Replacing(0)), False -> wait_for_replacement(events, True, remaining - 1)
    Ok(Connected(0)), True -> Ok(Nil)
    Ok(_), _ if remaining > 0 ->
      wait_for_replacement(events, replacing, remaining - 1)
    other, _ -> Error("Waiting for a replacement: " <> inspect(other))
  }
}
