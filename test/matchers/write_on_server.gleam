//// A matcher that sends the value of the chain to a probe server as `$1`
//// and gives the server's text of it.

import dream_postgres/codec.{type Codec}
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import fixtures/probe_sessions.{type ProbeSession, type ProbeSessions}
import gleam/option.{type Option, Some}

/// Write the value with `codec` as the parameter of
/// `SELECT $1::<type_sql>::text` on the server of the chosen version. The
/// chain goes on with the result: the server's text of the value, `None`
/// for NULL, or the reason that the probe failed.
///
/// ## Example
///
/// ```gleam
/// 7
/// |> should
/// |> write_on_server(sessions, codec.int, "int4")
/// |> be_ok()
/// |> be_some()
/// |> be_equal("7")
/// |> or_fail_with("Expected the server text 7")
/// ```
pub fn write_on_server(
  result: MatchResult(a),
  sessions: ProbeSessions,
  codec: Codec(a),
  type_sql: String,
) -> MatchResult(Result(Option(String), String)) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(value) -> write_on_chosen(sessions, codec, value, type_sql)
  }
}

fn write_on_chosen(
  sessions: ProbeSessions,
  codec: Codec(a),
  value: a,
  type_sql: String,
) -> MatchResult(Result(Option(String), String)) {
  case probe_sessions.chosen(sessions) {
    Ok(session) -> MatchOk(server_text(session, codec, value, type_sql))
    Error(reason) ->
      MatchFailed(AssertionFailure(
        operator: "write_on_server",
        message: "",
        payload: Some(CustomMatcherFailure(
          actual: reason,
          description: "expected a probe session of the chosen version",
        )),
      ))
  }
}

fn server_text(
  session: ProbeSession,
  codec: Codec(a),
  value: a,
  type_sql: String,
) -> Result(Option(String), String) {
  probe_sessions.write_text(
    session,
    codec,
    value,
    "SELECT $1::" <> type_sql <> "::text",
  )
}
