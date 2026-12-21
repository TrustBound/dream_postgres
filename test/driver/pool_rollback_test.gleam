//// Verify transaction cleanup with real savepoints and server-side locks.

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import driver/servers.{type Server, driver_servers}
import fixtures/pool_rollback.{
  BlockedCallerDied, CallerDied, Recovery, ReturnedNormally, read_recovery,
  read_timeout,
}
import gleam/int.{to_string}
import gleam/list.{map}

/// Check every supported version before simulating a lost rollback.
pub fn tests() -> TestSuite {
  describe("returning open transactions", [
    group("server sessions", map(driver_servers(), server_tests)),
    it("replaces a session whose ROLLBACK misses its deadline", fn() {
      // Act
      let answer = read_timeout()
      // Assert
      answer
      |> should
      |> be_equal(Ok(#(<<"Q", 13:32, "ROLLBACK", 0>>, Recovery(False, True))))
      |> or_fail_with("Expected the rollback frame and a new idle backend")
    }),
  ])
}

fn server_tests(server: Server) {
  group("PostgreSQL " <> to_string(server.version), [
    recovery_test(
      "rolls back an unfinished transaction before reusing its backend",
      server.port,
      ReturnedNormally,
    ),
    recovery_test(
      "reuses the same session after the holder exits in a transaction",
      server.port,
      CallerDied,
    ),
    recovery_test(
      "waits for an abandoned locked request before rollback",
      server.port,
      BlockedCallerDied,
    ),
  ])
}

fn recovery_test(name, port, ending) {
  it(name, fn() {
    // Act
    let answer = read_recovery(port, ending)
    // Assert
    answer
    |> should
    |> be_equal(Ok(Recovery(True, True)))
    |> or_fail_with(
      "Expected the same backend outside the original transaction",
    )
  })
}
