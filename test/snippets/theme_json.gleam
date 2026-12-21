import dream_postgres/json.{type Json, deserialize_json, gleam_json_to_json}
import gleam/dynamic/decode.{type Decoder, field, success}
import gleam/json.{type DecodeError, object} as gleam_json

pub type Theme {
  Theme(dark: Bool, font_size: Int)
}

/// The theme as a JSON document, for a `json` or a `jsonb` parameter.
pub fn theme_document(theme: Theme) -> Json {
  object([
    #("dark", gleam_json.bool(theme.dark)),
    #("font_size", gleam_json.int(theme.font_size)),
  ])
  |> gleam_json_to_json
}

/// The theme of a JSON document that a `json` or a `jsonb` column gave.
pub fn theme_from_document(document: Json) -> Result(Theme, DecodeError) {
  deserialize_json(document, theme_decoder())
}

fn theme_decoder() -> Decoder(Theme) {
  use dark <- field("dark", decode.bool)
  use font_size <- field("font_size", decode.int)
  success(Theme(dark:, font_size:))
}
