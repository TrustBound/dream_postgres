import dream_postgres/vector.{
  type VectorError, half_vector_to_list, half_vector_to_string,
  list_to_half_vector, list_to_vector, vector_to_list, vector_to_string,
}
import gleam/result.{try}

/// Format a dense embedding at two precisions.
pub fn format_embedding() -> Result(#(String, String, List(Float)), VectorError) {
  use dense <- try(list_to_vector([1.0, 0.0]))
  use compact <- try(list_to_half_vector(vector_to_list(dense)))
  Ok(#(
    vector_to_string(dense),
    half_vector_to_string(compact),
    half_vector_to_list(compact),
  ))
}
