import dream_postgres/codec.{get_codec_name, hstore, int, multirange}

/// Format extension and multirange codec names.
pub fn format_codec_labels() -> #(String, String) {
  #(get_codec_name(hstore()), get_codec_name(multirange(int)))
}
