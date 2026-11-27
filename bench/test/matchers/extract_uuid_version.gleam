//// Extracts the version of a UUID value.

import bench/workload.{type WorkloadValue, BytesValue}
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import gleam/option.{Some}
import gleam/string.{inspect}

/// Gives the version of a 16-byte value: the high 4 bits of byte 6.
/// Fails for any other value.
///
/// ```gleam
/// generate_value(UuidType, new(42))
/// |> pair.first
/// |> should
/// |> extract_uuid_version
/// |> be_equal(4)
/// |> or_fail_with("Expected a version 4 UUID")
/// ```
pub fn extract_uuid_version(
  result: MatchResult(WorkloadValue),
) -> MatchResult(Int) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(value) -> version_of(value)
  }
}

fn version_of(value: WorkloadValue) -> MatchResult(Int) {
  case value {
    BytesValue(<<_:bytes-size(6), version:4, _:bits-size(4), _:bytes-size(9)>>) ->
      MatchOk(version)
    _other ->
      MatchFailed(AssertionFailure(
        operator: "extract_uuid_version",
        message: "",
        payload: Some(CustomMatcherFailure(
          actual: inspect(value),
          description: "Expected 16 bytes",
        )),
      ))
  }
}
