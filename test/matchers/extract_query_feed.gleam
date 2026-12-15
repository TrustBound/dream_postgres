//// Gives backend messages to a query step, one at a time.

import dream_postgres/internal/driver/message.{type BackendMessage}
import dream_postgres/internal/driver/query/step.{
  type Step, type UnexpectedMessage, Send, Wait,
}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}

/// The bytes that the steps asked to send, in order, and what the last
/// step gave.
pub type QueryFeed(state, outcome) {
  QueryFeed(
    sent: BitArray,
    last: Result(Step(state, outcome, String), UnexpectedMessage(String)),
  )
}

/// Gives each message of the list to `step`, starting from `state`, while
/// the step waits or sends. Stops at the first step that finishes or gives
/// an error. Gives the messages that the steps sent, as bytes, and the last step.
///
/// ```gleam
/// [ParseComplete, ParameterDescriptions([]), NoData, ReadyForQuery(Idle)]
/// |> should
/// |> extract_query_feed(start.state, step_prepare)
/// |> extract_last_step
/// |> be_ok
/// |> be_equal(Finished(expected_outcome))
/// |> or_fail_with("Expected the statement description")
/// ```
pub fn extract_query_feed(
  result: MatchResult(List(BackendMessage(String))),
  state: state,
  step: fn(state, BackendMessage(String)) ->
    Result(Step(state, outcome, String), UnexpectedMessage(String)),
) -> MatchResult(QueryFeed(state, outcome)) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(messages) ->
      MatchOk(feed_from(
        QueryFeed(sent: <<>>, last: Ok(Wait(state))),
        messages,
        step,
      ))
  }
}

fn feed_from(
  fed: QueryFeed(state, outcome),
  messages: List(BackendMessage(String)),
  step: fn(state, BackendMessage(String)) ->
    Result(Step(state, outcome, String), UnexpectedMessage(String)),
) -> QueryFeed(state, outcome) {
  case fed.last, messages {
    Ok(Wait(state)), [message, ..rest]
    | Ok(Send(state:, ..)), [message, ..rest]
    -> feed_from(record(fed.sent, step(state, message)), rest, step)
    _, _ -> fed
  }
}

fn record(
  sent: BitArray,
  last: Result(Step(state, outcome, String), UnexpectedMessage(String)),
) -> QueryFeed(state, outcome) {
  case last {
    Ok(Send(bytes:, ..)) -> QueryFeed(sent: <<sent:bits, bytes:bits>>, last:)
    _other -> QueryFeed(sent:, last:)
  }
}
