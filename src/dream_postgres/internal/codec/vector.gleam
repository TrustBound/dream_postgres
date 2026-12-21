//// The codecs of the pgvector types, in pgvector's binary formats:
////
//// - `vector`: the dimensions (16 bits), 16 unused bits, then a float4
////   for each dimension.
//// - `halfvec`: the same, with a float2 for each dimension.
//// - `sparsevec`: the dimensions, the number of elements and 32 unused
////   bits (32 bits each), then the 0-based index of each element (32 bits
////   each), then a float4 for each element.

import dream_postgres/internal/codec/value_reading.{
  type DecodeIssue, type TypeLookup, Malformed, binary_bytes, is_base,
}
import dream_postgres/raw.{type Cell, type TypeDescription, Binary}
import dream_postgres/vector.{
  type HalfVector, type SparseVector, type Vector, half_vector_bytes,
  half_vector_of_bytes, sparse_vector_of_parts, sparse_vector_parts,
  vector_bytes, vector_of_bytes,
}
import gleam/bit_array.{byte_size}
import gleam/result.{replace_error, try}

// --- accepts -------------------------------------------------------------------

pub fn accepts_vector(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["vector"])
}

pub fn accepts_half_vector(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["halfvec"])
}

pub fn accepts_sparse_vector(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["sparsevec"])
}

// --- encode --------------------------------------------------------------------

// The value types hold only what pgvector takes, so an encode never fails.

pub fn encode_vector(
  value: Vector,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  let floats = vector_bytes(value)
  Ok(
    Binary(<<
      { byte_size(floats) / 4 }:size(16),
      0:size(16),
      floats:bits,
    >>),
  )
}

pub fn encode_half_vector(
  value: HalfVector,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  let floats = half_vector_bytes(value)
  Ok(
    Binary(<<
      { byte_size(floats) / 2 }:size(16),
      0:size(16),
      floats:bits,
    >>),
  )
}

pub fn encode_sparse_vector(
  value: SparseVector,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  let #(dimensions, indices, floats) = sparse_vector_parts(value)
  Ok(
    Binary(<<
      dimensions:size(32),
      { byte_size(floats) / 4 }:size(32),
      0:size(32),
      indices:bits,
      floats:bits,
    >>),
  )
}

// --- decode --------------------------------------------------------------------

pub fn decode_vector(
  value: Cell,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Vector, DecodeIssue) {
  use bytes <- try(binary_bytes(value))
  case bytes {
    <<dimensions:size(16), _unused:size(16), floats:bytes-size(dimensions * 4)>>
      if dimensions > 0
    ->
      vector_of_bytes(floats)
      |> replace_error(Malformed("the vector holds a float that is not finite"))
    _ -> Error(Malformed("the vector's dimensions do not match its floats"))
  }
}

pub fn decode_half_vector(
  value: Cell,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(HalfVector, DecodeIssue) {
  use bytes <- try(binary_bytes(value))
  case bytes {
    <<dimensions:size(16), _unused:size(16), floats:bytes-size(dimensions * 2)>>
      if dimensions > 0
    ->
      half_vector_of_bytes(floats)
      |> replace_error(Malformed(
        "the half vector holds a float that is not finite",
      ))
    _ ->
      Error(Malformed("the half vector's dimensions do not match its floats"))
  }
}

pub fn decode_sparse_vector(
  value: Cell,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(SparseVector, DecodeIssue) {
  use bytes <- try(binary_bytes(value))
  case bytes {
    <<
      dimensions:size(32),
      count:size(32),
      _unused:size(32),
      indices:bytes-size(count * 4),
      floats:bytes-size(count * 4),
    >>
      if dimensions > 0
    ->
      sparse_vector_of_parts(dimensions, indices, floats)
      |> replace_error(Malformed(
        "the sparse vector holds an index out of order or out of range, or a float that is not finite",
      ))
    _ -> Error(Malformed("the sparse vector's sizes do not match its elements"))
  }
}
