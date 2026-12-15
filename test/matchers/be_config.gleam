//// Checks that a config is the config that was expected.

import dream_postgres/config.{type Config}
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import gleam/option.{Some}
import gleam/string.{inspect}

/// Gives the config when it holds the same settings as the expected one. A
/// config holds a function, which two configs do not share, so this
/// compares the text that `string.inspect` prints for each. A failure
/// shows both texts.
///
/// ```gleam
/// parse_database_url("postgres://ada@db.example.com")
/// |> should
/// |> be_ok()
/// |> be_config(default_config() |> host("db.example.com") |> user("ada"))
/// |> or_fail_with("Expected the host and the user of the URL")
/// ```
pub fn be_config(
  result: MatchResult(Config),
  expected: Config,
) -> MatchResult(Config) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(actual) -> check_config(actual, expected)
  }
}

fn check_config(actual: Config, expected: Config) -> MatchResult(Config) {
  case inspect(actual) == inspect(expected) {
    True -> MatchOk(actual)
    False ->
      MatchFailed(AssertionFailure(
        operator: "be_config",
        message: "",
        payload: Some(CustomMatcherFailure(
          actual: inspect(actual),
          description: "Expected " <> inspect(expected),
        )),
      ))
  }
}
