//// Check public queries after managed processes exit.

import dream_postgres/error.{PoolHasNoDatabase, PoolStopped, RequestNotRecorded}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/pool_faults.{
  read_branch_exit, read_interruption, read_shutdown, read_worker_exit,
}
import fixtures/switch_pools.{read_role_switch, read_switch}
import gleam/dynamic.{string}

/// Each check starts a fresh OTP supervisor with a single application child.
pub fn tests() -> TestSuite {
  describe("owned supervision tree", [
    it("does not move an in-flight checkout to a new database role", fn() {
      // Act
      let result = read_role_switch()

      // Assert
      result
      |> should
      |> be_equal(Ok(#("dream", Error(PoolStopped), "dream_trust")))
      |> or_fail_with("Expected only the new checkout to run as the new user")
    }),
    it(
      "refuses a pending live checkout when the name switches to playback",
      fn() {
        // Act
        let answer = read_switch()

        // Assert
        answer
        |> should
        |> be_equal(Ok(#(PoolHasNoDatabase, RequestNotRecorded("SELECT 1"))))
        |> or_fail_with("Expected refusal and then an offline lookup")
      },
    ),
    it("retains the replacement even when the old checkout returns", fn() {
      // Act
      let result = read_interruption()

      // Assert
      result
      |> should
      |> be_equal(Ok(#(True, True)))
      |> or_fail_with(
        "Expected a different session inside the callback and the same one afterwards",
      )
    }),
    it("replaces a session after a shutdown signal during a hold", fn() {
      // Act
      let result = read_shutdown()

      // Assert
      result
      |> should
      |> be_equal(Ok(True))
      |> or_fail_with("Expected a new session after the shutdown signal")
    }),
    it("reconnects after a managed worker exits", fn() {
      // Act
      let result = read_worker_exit()

      // Assert
      result
      |> should
      |> be_equal(Ok(True))
      |> or_fail_with("Expected a new backend after the worker exited")
    }),
    it("reports abnormal shutdown if the worker supervisor dies", fn() {
      // Act
      let result = read_branch_exit()

      // Assert
      result
      |> should
      |> be_equal(Ok(#(True, string("a process of the pool stopped"))))
      |> or_fail_with("Expected the monitored failure and a restarted session")
    }),
  ])
}
