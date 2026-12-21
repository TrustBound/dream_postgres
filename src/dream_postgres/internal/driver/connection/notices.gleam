//// The notices and the notifications that the server sends: kept, and given to
//// the caller with the outcome of the next request.

import dream_postgres/internal/driver/connection/outcome.{
  type Notification, type Outcome, Notification, Outcome,
}
import dream_postgres/internal/driver/connection/settings.{ConnectionConfig}
import dream_postgres/internal/driver/connection/state.{type State, State}
import dream_postgres/internal/driver/message.{
  type ServerReport, type TransactionStatus,
}
import dream_postgres/internal/driver/query/step.{
  type AsynchronousMessage, type StatementResult, Notice, ParameterChanged,
} as query_step
import dream_postgres/internal/driver/sink.{
  type Delivery, Delivered, MapFailed, deliver,
}
import dream_postgres/internal/driver/trace.{later_warning_code}
import gleam/dict.{insert}
import gleam/list.{filter_map, fold, map, reverse}
import gleam/option.{None, Some}

/// Sends a notice to the notices subscriber, if any, and keeps it for the
/// outcome of the request that runs: the next request drops the notices
/// that no outcome took, so none goes with a later request. A
/// notification goes at once to the notifications subscriber when there
/// is one, in the order the server sent it, and is kept for the next
/// outcome otherwise.
pub fn keep_asynchronous(
  state: State(text),
  message: AsynchronousMessage(text),
) -> State(text) {
  case message, state.config.notifications {
    query_step.Notification(process_id:, channel:, payload:), Some(subscriber)
    ->
      deliver(subscriber, Notification(process_id:, channel:, payload:))
      |> keep_notifications(state, _)
    Notice(report:), _subscriber -> {
      let state = send_notice(state, report)
      State(
        ..state,
        pending: [message, ..state.pending],
        warning_code: later_warning_code(state.warning_code, report.code),
      )
    }
    query_step.Notification(..), None | ParameterChanged(..), _subscriber ->
      State(..state, pending: [message, ..state.pending])
  }
}

/// Sends a notice through the notices sink, if the process has one.
pub fn send_notice(
  state: State(text),
  report: ServerReport(text),
) -> State(text) {
  case state.config.notices {
    Some(notices) -> deliver(notices, report) |> keep_notices(state, _)
    None -> state
  }
}

pub fn is_notification(message: AsynchronousMessage(text)) -> Bool {
  case message {
    query_step.Notification(..) -> True
    Notice(..) | ParameterChanged(..) -> False
  }
}

/// One outcome for each statement. The last one carries the pending
/// notices and notifications. With no statement, they stay pending for
/// the next outcome.
pub fn outcomes_of(
  state: State(text),
  statements: List(StatementResult(text)),
  status: TransactionStatus,
) -> #(State(text), List(Outcome(text))) {
  let outcomes = map(statements, plain_outcome(_, status))
  case reverse(outcomes) {
    [] -> #(state, [])
    [last, ..earlier] -> {
      let #(state, last) = take_pending(state, last)
      #(state, reverse([last, ..earlier]))
    }
  }
}

/// Gives the outcome the pending notices and notifications, which are
/// then no longer pending.
pub fn take_pending(
  state: State(text),
  outcome: Outcome(text),
) -> #(State(text), Outcome(text)) {
  #(State(..state, pending: []), with_pending(outcome, state.pending))
}

pub fn plain_outcome(
  statement: StatementResult(text),
  status: TransactionStatus,
) -> Outcome(text) {
  Outcome(
    columns: statement.columns,
    result: statement.result,
    notices: [],
    notifications: [],
    transaction_status: status,
  )
}

/// Keeps the parameter changes, and adds the notices and notifications to
/// the pending ones.
pub fn after_step(
  state: State(text),
  messages: List(AsynchronousMessage(text)),
) -> State(text) {
  fold(messages, state, after_message)
}

/// A notices sink whose map crashed is dropped.
fn keep_notices(state: State(text), delivery: Delivery) -> State(text) {
  case delivery {
    Delivered -> state
    MapFailed ->
      State(..state, config: ConnectionConfig(..state.config, notices: None))
  }
}

/// A notifications sink whose map crashed is dropped.
fn keep_notifications(state: State(text), delivery: Delivery) -> State(text) {
  case delivery {
    Delivered -> state
    MapFailed ->
      State(
        ..state,
        config: ConnectionConfig(..state.config, notifications: None),
      )
  }
}

fn with_pending(
  outcome: Outcome(text),
  pending: List(AsynchronousMessage(text)),
) -> Outcome(text) {
  let messages = reverse(pending)
  Outcome(
    ..outcome,
    notices: filter_map(messages, notice_of),
    notifications: filter_map(messages, notification_of),
  )
}

fn notice_of(
  message: AsynchronousMessage(text),
) -> Result(ServerReport(text), Nil) {
  case message {
    Notice(report) -> Ok(report)
    _other -> Error(Nil)
  }
}

fn notification_of(
  message: AsynchronousMessage(text),
) -> Result(Notification(text), Nil) {
  case message {
    query_step.Notification(process_id:, channel:, payload:) ->
      Ok(Notification(process_id:, channel:, payload:))
    _other -> Error(Nil)
  }
}

fn after_message(
  state: State(text),
  message: AsynchronousMessage(text),
) -> State(text) {
  case message {
    ParameterChanged(name:, value:) ->
      State(..state, parameters: insert(state.parameters, name, value))
    _notice_or_notification -> keep_asynchronous(state, message)
  }
}
