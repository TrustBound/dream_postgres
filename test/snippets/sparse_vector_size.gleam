import dream_postgres/vector.{type SparseVector, get_sparse_vector_dimensions}

/// True when a sparse vector has the size of the vocabulary of the app.
pub fn is_vocabulary_size(vector: SparseVector, size: Int) -> Bool {
  get_sparse_vector_dimensions(vector) == size
}
