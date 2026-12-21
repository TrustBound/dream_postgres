//// Tracks the transaction of a connection from the outcome of each query
//// step.
////
//// The tracker knows the transaction status of the last ReadyForQuery. In
//// a failed transaction it also keeps the server error that aborted it, so
//// that a later command can say why the transaction failed. The error
//// stays until the transaction ends: a status that is not
//// `InFailedTransaction` clears it.
////
//// This module is internal to Dream Postgres.

import dream_postgres/internal/driver/message.{
  type ServerReport, type TransactionStatus, Idle, InFailedTransaction,
  InTransaction,
}
import dream_postgres/internal/driver/query/step.{
  type Failure, type Outcome, type SimpleQueryFailure, SimpleQueryFailure,
  create_failure_report,
}
import gleam/option.{type Option, None, or}

/// The transaction status of a connection, and the error that aborted its
/// transaction while that transaction is failed.
pub opaque type TransactionTracker(text) {
  TransactionTracker(
    status: TransactionStatus,
    aborting_error: Option(ServerReport(text)),
  )
}

/// The tracker of a new connection: not in a transaction.
///
/// ## Returns
///
/// A tracker with the status `Idle` and no error.
pub fn new_tracker() -> TransactionTracker(text) {
  TransactionTracker(status: Idle, aborting_error: None)
}

/// Updates the tracker from the status of a ReadyForQuery and the server
/// error of the step before it.
///
/// ## Parameters
///
/// - `tracker`: the tracker before the step
/// - `status`: the transaction status of the step's ReadyForQuery
/// - `error`: the server error of the step, if it had one
///
/// ## Returns
///
/// The tracker with the new status. In a failed transaction it keeps the
/// error that it already has; it takes `error` only when it has none.
/// Outside a failed transaction it has no error.
pub fn track(
  tracker: TransactionTracker(text),
  status: TransactionStatus,
  error: Option(ServerReport(text)),
) -> TransactionTracker(text) {
  case status {
    InFailedTransaction ->
      TransactionTracker(
        status:,
        aborting_error: or(tracker.aborting_error, error),
      )
    Idle | InTransaction -> TransactionTracker(status:, aborting_error: None)
  }
}

/// Updates the tracker from the outcome of a prepare or run step.
///
/// ## Parameters
///
/// - `tracker`: the tracker before the step
/// - `outcome`: the finished outcome of the step
///
/// ## Returns
///
/// The tracker after the step, as `track` gives it.
pub fn apply_step(
  tracker: TransactionTracker(text),
  outcome: Outcome(value, Failure(text), text),
) -> TransactionTracker(text) {
  track(tracker, outcome.status, handle_error(outcome.result))
}

/// Updates the tracker from the outcome of a simple query step.
///
/// ## Parameters
///
/// - `tracker`: the tracker before the step
/// - `outcome`: the finished outcome of the step
///
/// ## Returns
///
/// The tracker after the step, as `track` gives it.
pub fn apply_simple_query(
  tracker: TransactionTracker(text),
  outcome: Outcome(value, SimpleQueryFailure(text), text),
) -> TransactionTracker(text) {
  track(tracker, outcome.status, create_simple_query_error(outcome.result))
}

/// The transaction status of the last step.
///
/// ## Parameters
///
/// - `tracker`: the tracker
///
/// ## Returns
///
/// The status of the last ReadyForQuery, or `Idle` before any step.
pub fn get_transaction_status(
  tracker: TransactionTracker(text),
) -> TransactionStatus {
  tracker.status
}

/// The server error that aborted the current transaction.
///
/// ## Parameters
///
/// - `tracker`: the tracker
///
/// ## Returns
///
/// - `Some(report)`: the transaction is failed, and this error aborted it
/// - `None`: the transaction is not failed, or no tracked step saw the
///   error that aborted it
pub fn create_aborting_error(
  tracker: TransactionTracker(text),
) -> Option(ServerReport(text)) {
  tracker.aborting_error
}

fn handle_error(
  step_result: Result(value, Failure(text)),
) -> Option(ServerReport(text)) {
  case step_result {
    Ok(_) -> None
    Error(failure) -> create_failure_report(failure)
  }
}

fn create_simple_query_error(
  simple_query_result: Result(value, SimpleQueryFailure(text)),
) -> Option(ServerReport(text)) {
  case simple_query_result {
    Ok(_) -> None
    Error(SimpleQueryFailure(failure:, ..)) -> create_failure_report(failure)
  }
}
