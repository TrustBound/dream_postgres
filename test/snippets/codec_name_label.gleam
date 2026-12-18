import dream_postgres/codec.{get_codec_name, nullable, text}

/// The name of an optional text codec, as errors name it.
pub fn get_optional_text_name() -> String {
  get_codec_name(nullable(text))
}
