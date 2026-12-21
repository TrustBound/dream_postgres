//// A matcher that runs `SELECT <expression>` on a probe server, with the
//// expression of the chain, and reads the value with a codec.

import dream_errors.{type Error, get_cause}
import dream_postgres/codec.{type Codec}
import dream_postgres/error.{type PostgresError, type Reason}
import dream_postgres/query.{one, query}
import dream_postgres/row.{single}
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import fixtures/probe_sessions.{type ProbeSession, type ProbeSessions, chosen}
import gleam/option.{Some}
import gleam/result

/// Run `SELECT <expression>` on the server of the chosen version, in the
/// format of `codec`, and read the cell with `codec`. The chain goes on
/// with the result: the value, or why the read gave no value.
///
/// ## Example
///
/// ```gleam
/// "ROW(1.5::numeric, 'a')"
/// |> should
/// |> read_expression_on_server(sessions, record_codec)
/// |> be_ok()
/// |> be_equal("(1.5,a)")
/// |> or_fail_with("Expected the text form of the record")
/// ```
pub fn read_expression_on_server(
  result: MatchResult(String),
  sessions: ProbeSessions,
  codec: Codec(a),
) -> MatchResult(Result(a, Reason)) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(expression) -> read_on_chosen(sessions, codec, expression)
  }
}

fn read_on_chosen(
  sessions: ProbeSessions,
  codec: Codec(a),
  expression: String,
) -> MatchResult(Result(a, Reason)) {
  case chosen(sessions) {
    Ok(session) -> MatchOk(read_value(session, codec, expression))
    Error(reason) ->
      MatchFailed(AssertionFailure(
        operator: "read_expression_on_server",
        message: "",
        payload: Some(CustomMatcherFailure(
          actual: reason,
          description: "expected a probe session of the chosen version",
        )),
      ))
  }
}

fn read_value(
  session: ProbeSession,
  codec: Codec(a),
  expression: String,
) -> Result(a, Reason) {
  query("SELECT * FROM (SELECT " <> expression <> ") AS probe(value)")
  |> one(single(codec), session.connection)
  |> result.map_error(get_reason)
}

fn get_reason(failure: Error(PostgresError)) {
  get_cause(failure).reason
}
