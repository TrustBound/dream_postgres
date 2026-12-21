//// A matcher that starts a listener and a pool with the config of the chain,
//// runs work on them, and collects the messages of a subject.

import dream_errors.{type Error}
import dream_postgres/config.{type Config}
import dream_postgres/error.{type PostgresError, describe_error}
import dream_postgres/listener.{type Listener, start_listener, stop_listener}
import dream_postgres/pool.{type Connection, start_pool, stop_pool}
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import gleam/erlang/process.{type Subject, receive}
import gleam/list.{reverse}
import gleam/option.{Some}
import gleam/result

/// Start a listener and a pool with the config, run `work` with both,
/// stop them, and give each message that the subject got until none came
/// for `milliseconds`. The pool sends the `NOTIFY` of the work.
///
/// ## Example
///
/// ```gleam
/// server_pools.config(first_driver_server.port)
/// |> query_timeout(NoTimeout)
/// |> should
/// |> collect_with_listener_of(messages, within: 500, work: fn(listener, connection) {
///   use _subscription <- result.try(listen(listener, "jobs", messages))
///   run_sql("NOTIFY jobs, 'hello'", connection)
/// })
/// |> extract_listen_payloads()
/// |> be_equal([#("jobs", "hello")])
/// |> or_fail_with("Expected the notification on jobs")
/// ```
pub fn collect_with_listener_of(
  result: MatchResult(Config),
  subject: Subject(message),
  within milliseconds: Int,
  work work: fn(Listener, Connection) -> Result(a, Error(PostgresError)),
) -> MatchResult(List(message)) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(config) -> collect_on(config, subject, milliseconds, work)
  }
}

fn collect_on(
  config: Config,
  subject: Subject(message),
  milliseconds: Int,
  work: fn(Listener, Connection) -> Result(a, Error(PostgresError)),
) -> MatchResult(List(message)) {
  let collected = {
    use listener <- result.try(start_listener(config))
    use connection <- result.try(
      start_pool(config) |> result.map_error(stop_after(listener, _)),
    )
    let worked = work(listener, connection)
    let messages = collect(subject, milliseconds, [])
    stop_pool(connection)
    stop_listener(listener)
    result.replace(worked, messages)
  }
  case collected {
    Ok(messages) -> MatchOk(messages)
    Error(failure) ->
      MatchFailed(AssertionFailure(
        operator: "collect_with_listener_of",
        message: "",
        payload: Some(CustomMatcherFailure(
          actual: describe_error(failure),
          description: "expected the listener and the pool to start and the work to succeed",
        )),
      ))
  }
}

fn stop_after(
  listener: Listener,
  failure: Error(PostgresError),
) -> Error(PostgresError) {
  stop_listener(listener)
  failure
}

fn collect(
  subject: Subject(message),
  milliseconds: Int,
  collected: List(message),
) -> List(message) {
  case receive(subject, milliseconds) {
    Ok(message) -> collect(subject, milliseconds, [message, ..collected])
    Error(Nil) -> reverse(collected)
  }
}
