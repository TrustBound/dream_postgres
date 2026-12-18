import dream_postgres/vector.{type Vector, get_vector_dimensions}

/// True when a vector has the size of the embeddings of the app.
pub fn is_embedding_size(vector: Vector, size: Int) -> Bool {
  get_vector_dimensions(vector) == size
}
