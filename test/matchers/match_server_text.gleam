//// A matcher that checks a text form against the server: it sends the
//// value of the chain to a probe server as `$1` and compares the server's
//// text of it with the text that a `to_string` function gives.

import dream_postgres/codec.{type Codec}
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import fixtures/probe_sessions.{type ProbeSessions}
import gleam/option.{None, Some}
import gleam/result

/// Run `SELECT <expression>` on the server of the chosen version, with the
/// value written with `codec` as `$1`, and compare the server's text with
/// `to_string` of the value. The chain goes on with the text when the two
/// are the same.
///
/// ## Example
///
/// ```gleam
/// Tid(block: 0, offset: 1)
/// |> should
/// |> match_server_text(sessions, codec.tid, "$1::tid::text", tid_to_string)
/// |> be_equal("(0,1)")
/// |> or_fail_with("Expected the server's text (0,1)")
/// ```
pub fn match_server_text(
  result: MatchResult(a),
  sessions: ProbeSessions,
  codec: Codec(a),
  expression: String,
  to_string: fn(a) -> String,
) -> MatchResult(String) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(value) ->
      compare_texts(
        server_text(sessions, codec, value, expression),
        to_string(value),
      )
  }
}

fn server_text(
  sessions: ProbeSessions,
  codec: Codec(a),
  value: a,
  expression: String,
) -> Result(String, String) {
  use session <- result.try(probe_sessions.chosen(sessions))
  use text <- result.try(probe_sessions.write_text(
    session,
    codec,
    value,
    "SELECT " <> expression,
  ))
  case text {
    Some(text) -> Ok(text)
    None -> Error("the server gave NULL")
  }
}

fn compare_texts(
  server: Result(String, String),
  given: String,
) -> MatchResult(String) {
  case server {
    Ok(text) if text == given -> MatchOk(text)
    Ok(text) -> failure("the server's text " <> text, given)
    Error(reason) -> failure(reason, given)
  }
}

fn failure(actual: String, given: String) -> MatchResult(String) {
  MatchFailed(AssertionFailure(
    operator: "match_server_text",
    message: "",
    payload: Some(CustomMatcherFailure(
      actual:,
      description: "expected the server's text " <> given,
    )),
  ))
}
