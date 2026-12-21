//// Reads a parameter with a codec, as an interceptor does.

import dream_postgres/codec.{type Codec, type Field}
import dream_postgres/interceptor.{
  type ParameterReadError, deserialize_parameter,
}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}

/// Gives the result of `read_parameter` with the codec.
///
/// ```gleam
/// query("SELECT $1")
/// |> secret_parameter(int, 7)
/// |> statement_parameters
/// |> should
/// |> extract_first
/// |> read_parameter_as(int)
/// |> be_error()
/// |> be_equal(SecretParameter(codec_name: "int"))
/// |> or_fail_with("Expected the secret parameter not to be read")
/// ```
pub fn read_parameter_as(
  result: MatchResult(Field),
  codec: Codec(a),
) -> MatchResult(Result(a, ParameterReadError)) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(parameter) -> MatchOk(deserialize_parameter(parameter, codec))
  }
}
