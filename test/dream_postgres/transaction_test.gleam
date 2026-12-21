//// Public transaction behavior.

import dream_errors.{Invalid}
import dream_postgres/error.{
  NoConnection, NoRows, PostgresError, RollbackAlsoFailed,
}
import dream_postgres/transaction.{create_rollback_failure}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/option.{None}

pub fn tests() -> TestSuite {
  describe("transaction", [
    it("both failures after rollback", fn() {
      // Act
      let value =
        create_rollback_failure(
          Invalid("missing", PostgresError(None, None, NoRows)),
          PostgresError(None, None, NoConnection),
        )

      // Assert
      value
      |> should
      |> be_equal(PostgresError(
        None,
        None,
        RollbackAlsoFailed(
          Invalid("missing", PostgresError(None, None, NoRows)),
          PostgresError(None, None, NoConnection),
        ),
      ))
      |> or_fail_with("Expected both failures after rollback")
    }),
  ])
}
