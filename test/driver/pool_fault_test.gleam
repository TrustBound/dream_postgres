//// Check public queries after managed processes exit.

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/pool_faults.{
  read_branch_exit, read_interruption, read_shutdown, read_worker_exit,
}
import gleam/dynamic

/// Each check starts a fresh OTP supervisor with a single application child.
pub fn tests() -> TestSuite {
  describe("owned supervision tree", [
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
      |> be_equal(Ok(#(True, dynamic.string("a process of the pool stopped"))))
      |> or_fail_with("Expected the monitored failure and a restarted session")
    }),
  ])
}
