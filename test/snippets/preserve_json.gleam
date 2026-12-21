import dream_postgres/json.{json_to_string, parse_json}
import gleam/json.{type DecodeError} as _
import gleam/result.{map}

/// Validate the JSON text without changing its whitespace.
pub fn validate_json_text(text: String) -> Result(String, DecodeError) {
  parse_json(text) |> map(json_to_string)
}
