//// A matcher that checks a built-in codec against its mapping in
//// `codec.built_in_codecs`, on a probe server.

import dream_postgres/codec.{type Codec, built_in_codecs, codec_to_hidden}
import dream_postgres/internal/codec/codec_type
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import fixtures/probe_sessions.{type ProbeSession, type ProbeSessions}
import gleam/dict
import gleam/list
import gleam/option.{Some}
import gleam/result

/// Find the mapping whose `code` is `code`, and give each of its
/// PostgreSQL types that the codec of the chain does not accept on the
/// server of the chosen version. The chain goes on with those types, so a
/// codec that matches its mapping gives `[]`.
///
/// ## Example
///
/// ```gleam
/// codec.int
/// |> should
/// |> accept_mapped_types(sessions, "int")
/// |> be_equal([])
/// |> or_fail_with("Expected int to accept every type of its mapping")
/// ```
pub fn accept_mapped_types(
  result: MatchResult(Codec(a)),
  sessions: ProbeSessions,
  code: String,
) -> MatchResult(List(String)) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(codec) -> refused_types(codec, sessions, code)
  }
}

fn refused_types(
  codec: Codec(a),
  sessions: ProbeSessions,
  code: String,
) -> MatchResult(List(String)) {
  let found = {
    use session <- result.try(probe_sessions.chosen(sessions))
    use mapping <- result.map(
      list.find(built_in_codecs(), fn(mapping) { mapping.code == code })
      |> result.replace_error("no mapping has the code " <> code),
    )
    list.filter(mapping.postgres_types, refused(session, codec, _))
  }
  case found {
    Ok(types) -> MatchOk(types)
    Error(reason) ->
      MatchFailed(AssertionFailure(
        operator: "accept_mapped_types",
        message: "",
        payload: Some(CustomMatcherFailure(
          actual: reason,
          description: "expected a mapping and a probe session",
        )),
      ))
  }
}

fn refused(session: ProbeSession, codec: Codec(a), type_name: String) -> Bool {
  case
    dict.values(session.types)
    |> list.find(fn(description) { description.name == type_name })
  {
    Ok(description) ->
      !codec_type.accepts(
        codec_to_hidden(codec),
        description,
        probe_sessions.lookup(session),
      )
    Error(Nil) -> True
  }
}
