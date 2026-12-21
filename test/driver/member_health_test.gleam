//// Health checks, ordered recovery notifications and clean termination.

import dream_postgres/config.{Connected, Free, Replacing, Returned}
import dream_postgres/error.{ClosedByServer, ConnectionLost}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/types.{Test}
import dream_test/unit.{describe, group, it}
import driver/servers.{type Server, driver_servers}
import fixtures/member_health.{
  Closed, Replacement, ServerTerminated, SocketClosed, Stalled, read_health_loss,
  read_idle_loss, read_interval, read_replacement, read_shutdown,
}
import gleam/int.{to_string}
import gleam/list.{map}
import gleam/option.{Some}

/// Exercise the pool with a real PostgreSQL server and a local connection proxy.
pub fn tests() -> TestSuite {
  describe("member health", [
    group("idle sockets", map(driver_servers(), server_tests)),
    it("checks a newly idle member", fn() {
      // Act
      let result = read_interval(10)

      // Assert
      result
      |> should
      |> be_equal(Ok("true"))
      |> or_fail_with(
        "Expected the server to observe a SELECT 1 after a full idle interval",
      )
    }),
    it("skips a member used during the current interval", fn() {
      // Act
      let result = read_interval(100)

      // Assert
      result
      |> should
      |> be_equal(Ok("true"))
      |> or_fail_with("Expected a full 100 milliseconds since the last request")
    }),
    it("replaces a stalled health check at the public deadline", fn() {
      // Act
      let result = read_health_loss(Stalled)

      // Assert
      result
      |> should
      |> be_equal(Ok(#(<<"Q", 13:32, "SELECT 1", 0>>, True)))
      |> or_fail_with("Expected the health query followed by a new backend")
    })
      |> allow_health_deadline,
    it("ignores the failed connection after replacement", fn() {
      // Act
      let result = read_health_loss(Closed)

      // Assert
      result
      |> should
      |> be_equal(Ok(#(<<"Q", 13:32, "SELECT 1", 0>>, True)))
      |> or_fail_with(
        "Expected a new session despite the slow automatic reconnect",
      )
    }),
    it("sends Terminate on shutdown", fn() {
      // Act
      let result = read_shutdown()

      // Assert
      result
      |> should
      |> be_equal(Ok(<<"X", 4:32>>))
      |> or_fail_with("Expected a complete PostgreSQL Terminate frame")
    }),
    it("reports a held session loss before giving out its replacement", fn() {
      // Act
      let result = read_replacement()

      // Assert
      result
      |> should
      |> be_equal(
        Ok(Replacement(
          [Connected(0), Free(0)],
          ConnectionLost(ClosedByServer),
          [Returned(0), Replacing(0), Connected(0), Free(0)],
          True,
        )),
      )
      |> or_fail_with(
        "Expected the ordered events, close reason and new backend",
      )
    }),
  ])
}

fn server_tests(server: Server) {
  group("PostgreSQL " <> to_string(server.version), [
    it("reconnects after the idle socket closes", fn() {
      // Act
      let answer = read_idle_loss(server.port, SocketClosed)

      // Assert
      answer
      |> should
      |> be_equal(Ok(#(SocketClosed, True)))
      |> or_fail_with("Expected an orderly disconnect and a new backend")
    }),
    it("reconnects after PostgreSQL terminates the idle session", fn() {
      // Act
      let answer = read_idle_loss(server.port, ServerTerminated)

      // Assert
      answer
      |> should
      |> be_equal(Ok(#(ServerTerminated, True)))
      |> or_fail_with("Expected SQLSTATE 57P01 and a new backend")
    }),
  ])
}

// The public health timeout alone takes five seconds. Allow time to connect
// and observe the next backend after that real deadline has elapsed.
fn allow_health_deadline(node) {
  case node {
    Test(..) -> Test(..node, timeout_ms: Some(15_000))
    other -> other
  }
}
