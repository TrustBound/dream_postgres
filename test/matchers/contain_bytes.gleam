//// A matcher that checks that one of the byte strings of the chain holds
//// some bytes.

import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import gleam/bit_array.{starts_with}
import gleam/list.{any}
import gleam/option.{Some}
import gleam/string.{inspect}

/// Pass when one of the byte strings holds `expected` somewhere in it. The
/// chain goes on with the byte strings.
///
/// ## Example
///
/// ```gleam
/// query_tree_bytes(config, sql)
/// |> should
/// |> be_ok()
/// |> contain_bytes(<<0xE6, 0x9C, "\n":utf8>>)
/// |> or_fail_with("Expected the cut character as bytes")
/// ```
pub fn contain_bytes(
  result: MatchResult(List(BitArray)),
  expected: BitArray,
) -> MatchResult(List(BitArray)) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(byte_strings) -> check_bytes(byte_strings, expected)
  }
}

fn check_bytes(
  byte_strings: List(BitArray),
  expected: BitArray,
) -> MatchResult(List(BitArray)) {
  case any(byte_strings, holds(_, expected)) {
    True -> MatchOk(byte_strings)
    False ->
      MatchFailed(AssertionFailure(
        operator: "contain_bytes",
        message: "",
        payload: Some(CustomMatcherFailure(
          actual: inspect(byte_strings),
          description: "expected bytes holding " <> inspect(expected),
        )),
      ))
  }
}

fn holds(bytes: BitArray, expected: BitArray) -> Bool {
  case starts_with(bytes, expected), bytes {
    True, _ -> True
    False, <<_, rest:bytes>> -> holds(rest, expected)
    False, _ -> False
  }
}
