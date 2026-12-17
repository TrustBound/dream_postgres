import dream_postgres/vector.{type HalfVector, get_half_vector_dimensions}

/// True when a half vector has the size of the embeddings of the app.
pub fn is_half_embedding_size(vector: HalfVector, size: Int) -> Bool {
  get_half_vector_dimensions(vector) == size
}
