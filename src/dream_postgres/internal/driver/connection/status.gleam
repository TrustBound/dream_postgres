//// What a caller reads of the connection without a request to the server: its
//// transaction status and its server parameters.

import dream_postgres/internal/driver/connection/call.{
  type Connection, request, snapshot,
}
import dream_postgres/internal/driver/connection/process_message.{
  type Snapshot, SettledStatusRequest,
}
import dream_postgres/internal/driver/connection/request_failure.{
  type ConnectionStateError, type SettleError, SettleFailed,
}
import dream_postgres/internal/driver/deadline.{type RequestDeadline}
import dream_postgres/internal/driver/message.{
  type ServerReport, type TransactionStatus,
}
import gleam/dict.{get}
import gleam/option.{type Option, from_result}
import gleam/result.{map}

/// The transaction status after the last request.
///
/// The caller waits at most the reply margin of the connection: its cancel
/// timeout plus its setup timeout. The process reads its own state, so it
/// answers at once, except while it reconnects: a reconnect blocks it for
/// at most the setup timeout.
///
/// ## Parameters
///
/// - `connection`: the connection
///
/// ## Returns
///
/// - `Ok(TransactionStatus)`: idle, in a transaction, or in a failed one
/// - `Error(ProcessGone)`: the process is gone
/// - `Error(NoAnswerInTime)`: the process did not answer within the reply
///   margin
pub fn get_transaction_status(
  connection: Connection(text),
) -> Result(TransactionStatus, ConnectionStateError) {
  snapshot(connection) |> map(snapshot_status)
}

/// The transaction status after the running request and every request
/// that waits before this one finished, for example the requests of a
/// caller that stopped waiting. A pool reads it before it hands the
/// connection to the next holder.
///
/// ## Parameters
///
/// - `connection`: the connection
/// - `deadline`: how long the request may take: `Within(milliseconds)`, or
///   `Unbounded` to wait until the server answers
///
/// ## Returns
///
/// - `Ok(TransactionStatus)`: idle, in a transaction, or in a failed one
/// - `Error(SettleNotConnected(error))`: a supervised process has not
///   connected yet
/// - `Error(SettleFailed(failure))`: the connection is lost, the process
///   is gone, or the deadline passed
pub fn get_settled_transaction_status(
  deadline: RequestDeadline,
  connection: Connection(text),
) -> Result(TransactionStatus, SettleError(text)) {
  request(SettledStatusRequest, deadline, connection, run: SettleFailed)
}

/// The report of the statement that failed the transaction.
///
/// The caller waits at most the reply margin of the connection: its cancel
/// timeout plus its setup timeout. The process reads its own state, so it
/// answers at once, except while it reconnects: a reconnect blocks it for
/// at most the setup timeout.
///
/// ## Parameters
///
/// - `connection`: the connection
///
/// ## Returns
///
/// - `Ok(Some(report))`: while the transaction status is
///   `InFailedTransaction`
/// - `Ok(None)`: in any other status. It clears when the status is idle
///   again.
/// - `Error(ProcessGone)`: the process is gone
/// - `Error(NoAnswerInTime)`: the process did not answer within the reply
///   margin
pub fn get_abort_reason(
  connection: Connection(text),
) -> Result(Option(ServerReport(text)), ConnectionStateError) {
  snapshot(connection) |> map(get_snapshot_aborted_by)
}

/// A run-time parameter that the server reported, for example
/// `server_version` or `TimeZone`, with its latest value.
///
/// The caller waits at most the reply margin of the connection: its cancel
/// timeout plus its setup timeout. The process reads its own state, so it
/// answers at once, except while it reconnects: a reconnect blocks it for
/// at most the setup timeout.
///
/// ## Parameters
///
/// - `connection`: the connection
/// - `name`: the parameter's name
///
/// ## Returns
///
/// - `Ok(Some(value))`: the latest value
/// - `Ok(None)`: the server reported no parameter of that name
/// - `Error(ProcessGone)`: the process is gone
/// - `Error(NoAnswerInTime)`: the process did not answer within the reply
///   margin
pub fn get_server_parameter(
  name: String,
  connection: Connection(text),
) -> Result(Option(text), ConnectionStateError) {
  snapshot(connection) |> map(get_parameter_of(_, name))
}

fn snapshot_status(snapshot: Snapshot(text)) -> TransactionStatus {
  snapshot.transaction_status
}

fn get_snapshot_aborted_by(
  snapshot: Snapshot(text),
) -> Option(ServerReport(text)) {
  snapshot.aborted_by
}

fn get_parameter_of(snapshot: Snapshot(text), name: String) -> Option(text) {
  get(snapshot.parameters, name) |> from_result
}
