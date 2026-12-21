//// Tests for `dream_postgres/internal/driver/transaction`: the transaction status
//// and the error that aborted a failed transaction, after each outcome.

import dream_postgres/internal/driver/message.{
  type ServerReport, type TransactionStatus, Idle, InFailedTransaction,
  InTransaction,
}
import dream_postgres/internal/driver/query/step.{
  type Failure, type Outcome, type SimpleQueryFailure, CopyNotSupported, Outcome,
  ServerError, SimpleQueryFailure,
}
import dream_postgres/internal/driver/transaction.{
  apply_simple_query, apply_step, create_aborting_error, get_transaction_status,
  new_tracker, track,
}
import dream_test/matchers.{be_equal, be_none, be_some, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/server_report.{server_report}
import gleam/option.{None, Some}

/// The tests of the transaction tracker.
pub fn tests() -> TestSuite {
  describe("dream_postgres/internal/driver/transaction", [
    it("starts with the status Idle", fn() {
      // Act
      let status = get_transaction_status(new_tracker())

      // Assert
      status
      |> should
      |> be_equal(Idle)
      |> or_fail_with("Expected Idle")
    }),
    it("starts with no error", fn() {
      // Act
      let error = create_aborting_error(new_tracker())

      // Assert
      error
      |> should
      |> be_none
      |> or_fail_with("Expected no error")
    }),
    it("keeps the status of the last step", fn() {
      // Arrange
      let outcome = step_outcome(Ok(Nil), InTransaction)

      // Act
      let tracker = apply_step(new_tracker(), outcome)

      // Assert
      get_transaction_status(tracker)
      |> should
      |> be_equal(InTransaction)
      |> or_fail_with("Expected InTransaction")
    }),
    it("keeps the error that aborted the transaction", fn() {
      // Arrange
      let outcome =
        step_outcome(Error(ServerError(division())), InFailedTransaction)

      // Act
      let tracker = apply_step(new_tracker(), outcome)

      // Assert
      create_aborting_error(tracker)
      |> should
      |> be_some
      |> be_equal(division())
      |> or_fail_with("Expected the division error")
    }),
    it("keeps the first error while the transaction stays failed", fn() {
      // Arrange
      let first =
        step_outcome(Error(ServerError(division())), InFailedTransaction)
      let second =
        step_outcome(
          Error(
            ServerError(server_report(
              "ERROR",
              "25P02",
              "current transaction is aborted",
            )),
          ),
          InFailedTransaction,
        )

      // Act
      let tracker =
        new_tracker()
        |> apply_step(first)
        |> apply_step(second)

      // Assert
      create_aborting_error(tracker)
      |> should
      |> be_some
      |> be_equal(division())
      |> or_fail_with("Expected the first error")
    }),
    it("clears the error when the transaction ends", fn() {
      // Arrange
      let failed =
        step_outcome(Error(ServerError(division())), InFailedTransaction)
      let rolled_back = step_outcome(Ok(Nil), Idle)

      // Act
      let tracker =
        new_tracker()
        |> apply_step(failed)
        |> apply_step(rolled_back)

      // Assert
      create_aborting_error(tracker)
      |> should
      |> be_none
      |> or_fail_with("Expected no error after the rollback")
    }),
    it("clears the error after a rollback to a savepoint", fn() {
      // Arrange
      let failed =
        step_outcome(Error(ServerError(division())), InFailedTransaction)
      let restored = step_outcome(Ok(Nil), InTransaction)

      // Act
      let tracker =
        new_tracker()
        |> apply_step(failed)
        |> apply_step(restored)

      // Assert
      create_aborting_error(tracker)
      |> should
      |> be_none
      |> or_fail_with("Expected no error in the restored transaction")
    }),
    it("keeps the error of a refused COPY", fn() {
      // Arrange
      let outcome =
        step_outcome(
          Error(CopyNotSupported(Some(division()))),
          InFailedTransaction,
        )

      // Act
      let tracker = apply_step(new_tracker(), outcome)

      // Assert
      create_aborting_error(tracker)
      |> should
      |> be_some
      |> be_equal(division())
      |> or_fail_with("Expected the error of the COPY")
    }),
    it("keeps the error that aborted a simple query", fn() {
      // Arrange
      let outcome =
        simple_query_outcome(
          Error(SimpleQueryFailure(
            completed: [],
            failure: ServerError(division()),
          )),
          InFailedTransaction,
        )

      // Act
      let tracker = apply_simple_query(new_tracker(), outcome)

      // Assert
      create_aborting_error(tracker)
      |> should
      |> be_some
      |> be_equal(division())
      |> or_fail_with("Expected the error of the simple query")
    }),
    it("keeps the status of a simple query that succeeded", fn() {
      // Arrange
      let outcome = simple_query_outcome(Ok(Nil), InTransaction)

      // Act
      let tracker = apply_simple_query(new_tracker(), outcome)

      // Assert
      get_transaction_status(tracker)
      |> should
      |> be_equal(InTransaction)
      |> or_fail_with("Expected InTransaction")
    }),
    it("has no error for a failed transaction that no step saw fail", fn() {
      // Act
      let tracker = track(new_tracker(), InFailedTransaction, None)

      // Assert
      create_aborting_error(tracker)
      |> should
      |> be_none
      |> or_fail_with("Expected no error")
    }),
  ])
}

fn step_outcome(
  result: Result(Nil, Failure(String)),
  status: TransactionStatus,
) -> Outcome(Nil, Failure(String), String) {
  Outcome(result:, status:, asynchronous_messages: [])
}

fn simple_query_outcome(
  result: Result(Nil, SimpleQueryFailure(String)),
  status: TransactionStatus,
) -> Outcome(Nil, SimpleQueryFailure(String), String) {
  Outcome(result:, status:, asynchronous_messages: [])
}

fn division() -> ServerReport(String) {
  server_report("ERROR", "22012", "division by zero")
}
