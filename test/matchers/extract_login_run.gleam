//// Runs a started login through the messages of a server.

import dream_postgres/internal/driver/login.{
  type LoginError, type LoginMessage, type LoginOutcome, type LoginStartError,
  type LoginState, type LoginStep, Continue, LoggedIn, serialize_login_message,
  step,
}
import dream_postgres/internal/driver/message.{type BackendMessage}
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import gleam/list.{reverse}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}
import gleam/string.{inspect}

/// What a login gave: the bytes of each reply in order, and the outcome if
/// it ended.
pub type LoginRun {
  LoginRun(replies: List(BitArray), outcome: Option(LoginOutcome(String)))
}

/// Takes the result of `start`, and gives each message to `step` in turn.
/// Gives the replies and the outcome, or the first error of `step`. The
/// run stops when the login ends or the messages end. Fails when `start`
/// failed.
///
/// ```gleam
/// started
/// |> should
/// |> extract_login_run([AuthenticationOk, ReadyForQuery(Idle)])
/// |> be_ok
/// |> be_equal(LoginRun([], Some(outcome)))
/// |> or_fail_with("Expected a login with no password")
/// ```
pub fn extract_login_run(
  result: MatchResult(
    Result(#(LoginState(String), LoginMessage(String)), LoginStartError),
  ),
  messages: List(BackendMessage(String)),
) -> MatchResult(Result(LoginRun, LoginError(String))) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(started) -> run_started(started, messages)
  }
}

fn run_started(
  started: Result(#(LoginState(String), LoginMessage(String)), LoginStartError),
  messages: List(BackendMessage(String)),
) -> MatchResult(Result(LoginRun, LoginError(String))) {
  case started {
    Ok(started) -> MatchOk(run(started, messages))
    Error(error) ->
      MatchFailed(AssertionFailure(
        operator: "extract_login_run",
        message: "",
        payload: Some(CustomMatcherFailure(
          actual: inspect(error),
          description: "Expected a login that started",
        )),
      ))
  }
}

fn run(
  started: #(LoginState(String), LoginMessage(String)),
  messages: List(BackendMessage(String)),
) -> Result(LoginRun, LoginError(String)) {
  run_messages(started.0, messages, [])
}

fn run_messages(
  state: LoginState(String),
  messages: List(BackendMessage(String)),
  replies: List(BitArray),
) -> Result(LoginRun, LoginError(String)) {
  case messages {
    [] -> Ok(LoginRun(reverse(replies), None))
    [message, ..rest] ->
      step(state, message) |> try(next_step(_, rest, replies))
  }
}

fn next_step(
  login_step: LoginStep(String),
  rest: List(BackendMessage(String)),
  replies: List(BitArray),
) -> Result(LoginRun, LoginError(String)) {
  case login_step {
    Continue(state:, reply:) ->
      run_messages(state, rest, add_reply(replies, reply))
    LoggedIn(outcome:) -> Ok(LoginRun(reverse(replies), Some(outcome)))
  }
}

fn add_reply(
  replies: List(BitArray),
  reply: Option(LoginMessage(String)),
) -> List(BitArray) {
  case reply {
    Some(message) -> [serialize_login_message(message), ..replies]
    None -> replies
  }
}
