import dream_postgres/vector.{
  type SparseVectorError, dict_to_sparse_vector, sparse_vector_to_dict,
  sparse_vector_to_string,
}
import gleam/dict.{from_list, to_list}
import gleam/result.{map}

/// Show the server text alongside the zero-based elements.
pub fn format_sparse_embedding() -> Result(
  #(String, List(#(Int, Float))),
  SparseVectorError,
) {
  use sparse <- map(dict_to_sparse_vector(3, from_list([#(1, 1.0)])))
  #(sparse_vector_to_string(sparse), to_list(sparse_vector_to_dict(sparse)))
}
