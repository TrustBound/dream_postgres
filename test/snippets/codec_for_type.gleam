import dream_postgres/codec.{type CodecMapping, standard_codecs}
import gleam/list.{contains, find}

/// The first standard codec that reads `type_name`, for example the
/// mapping of `codec.int` for `int4`.
pub fn codec_for_type(type_name: String) -> Result(CodecMapping, Nil) {
  standard_codecs()
  |> find(accepts(_, type_name))
}

fn accepts(mapping: CodecMapping, type_name: String) -> Bool {
  contains(mapping.postgres_types, type_name)
}
