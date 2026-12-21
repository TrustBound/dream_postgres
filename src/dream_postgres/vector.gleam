//// The Gleam values of the pgvector extension's types: `vector`,
//// `halfvec` and `sparsevec`. Each type is opaque, so a value always holds
//// what pgvector takes: from 1 to 16000 dimensions of finite floats.

import dream_postgres/internal/text_form/float_text.{format_float4_text}
import gleam/bit_array.{byte_size}
import gleam/dict.{type Dict, from_list, to_list}
import gleam/int.{compare, to_string}
import gleam/list.{index_fold, length, reverse, sort, try_fold, zip}
import gleam/result.{replace, try}
import gleam/string.{join}

/// A `vector`: floats of 4 bytes.
pub opaque type Vector {
  Vector(floats: BitArray)
}

/// A `halfvec`: floats of 2 bytes.
pub opaque type HalfVector {
  HalfVector(floats: BitArray)
}

/// A `sparsevec`: the dimensions, and the elements that are not zero.
pub opaque type SparseVector {
  SparseVector(dimensions: Int, indices: BitArray, floats: BitArray)
}

/// Why a list of floats is not a `vector` or a `halfvec`.
pub type VectorError {
  /// The vector contains no components.
  NoDimensions
  /// The dense vector exceeds the supported dimension count.
  TooManyDimensions(dimensions: Int, maximum: Int)
  /// A dense vector element exceeds the magnitude supported by its format.
  FloatTooLarge(position: Int, value: Float, maximum: Float)
}

/// Why a dict is not a `sparsevec`.
pub type SparseVectorError {
  /// The requested sparse dimension count falls outside the permitted range.
  DimensionsOutOfRange(dimensions: Int, maximum: Int)
  /// The zero-based index is outside the declared sparse vector.
  IndexOutOfRange(index: Int, dimensions: Int)
  /// A sparse element exceeds the maximum representable magnitude.
  ElementTooLarge(index: Int, value: Float, maximum: Float)
  /// The sparse vector has more nonzero entries than its format supports.
  TooManyElements(count: Int, maximum: Int)
}

const max_vector_dimensions = 16_000

const max_sparse_dimensions = 1_000_000_000

const max_sparse_elements = 16_000

const max_float4 = 3.4028234663852886e38

const max_float2 = 65_504.0

// --- Helpers -----------------------------------------------------------------

type FloatSize {
  TwoBytes
  FourBytes
}

/// The vector `[0]`, the codec's placeholder.
@internal
pub const placeholder_vector = Vector(<<0:size(32)>>)

/// The half vector `[0]`, the codec's placeholder.
@internal
pub const placeholder_half_vector = HalfVector(<<0:size(16)>>)

/// The sparse vector of 1 dimension and no elements, the codec's
/// placeholder.
@internal
pub const placeholder_sparse_vector = SparseVector(1, <<>>, <<>>)

/// A vector of the floats, each rounded to the nearest float of 4 bytes.
///
/// ### Format a dense embedding at two precisions <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/embedding.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/vector.{
///   type VectorError, half_vector_to_list, half_vector_to_string,
///   list_to_half_vector, list_to_vector, vector_to_list, vector_to_string,
/// }
/// import gleam/result.{try}
///
/// /// Format a dense embedding at two precisions.
/// pub fn format_embedding() -> Result(#(String, String, List(Float)), VectorError) {
///   use dense <- try(list_to_vector([1.0, 0.0]))
///   use compact <- try(list_to_half_vector(vector_to_list(dense)))
///   Ok(#(
///     vector_to_string(dense),
///     half_vector_to_string(compact),
///     half_vector_to_list(compact),
///   ))
/// }
/// ```
pub fn list_to_vector(floats: List(Float)) -> Result(Vector, VectorError) {
  serialize_floats(floats, FourBytes, max_float4)
  |> result.map(Vector)
}

/// The floats of a vector, in order.
///
/// ### Format a dense embedding at two precisions <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/embedding.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/vector.{
///   type VectorError, half_vector_to_list, half_vector_to_string,
///   list_to_half_vector, list_to_vector, vector_to_list, vector_to_string,
/// }
/// import gleam/result.{try}
///
/// /// Format a dense embedding at two precisions.
/// pub fn format_embedding() -> Result(#(String, String, List(Float)), VectorError) {
///   use dense <- try(list_to_vector([1.0, 0.0]))
///   use compact <- try(list_to_half_vector(vector_to_list(dense)))
///   Ok(#(
///     vector_to_string(dense),
///     half_vector_to_string(compact),
///     half_vector_to_list(compact),
///   ))
/// }
/// ```
pub fn vector_to_list(vector: Vector) -> List(Float) {
  deserialize_floats(vector.floats, FourBytes, [])
}

/// Gets the number of dimensions of a vector.
///
/// Returns the number of floats in the vector.
///
/// ### Check the size of an embedding <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/vector_size.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/vector.{type Vector, get_vector_dimensions}
///
/// /// True when a vector has the size of the embeddings of the app.
/// pub fn is_embedding_size(vector: Vector, size: Int) -> Bool {
///   get_vector_dimensions(vector) == size
/// }
/// ```
pub fn get_vector_dimensions(vector: Vector) -> Int {
  byte_size(vector.floats) / 4
}

/// A half vector of the floats, each rounded to the nearest float of 2
/// bytes.
///
/// ### Format a dense embedding at two precisions <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/embedding.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/vector.{
///   type VectorError, half_vector_to_list, half_vector_to_string,
///   list_to_half_vector, list_to_vector, vector_to_list, vector_to_string,
/// }
/// import gleam/result.{try}
///
/// /// Format a dense embedding at two precisions.
/// pub fn format_embedding() -> Result(#(String, String, List(Float)), VectorError) {
///   use dense <- try(list_to_vector([1.0, 0.0]))
///   use compact <- try(list_to_half_vector(vector_to_list(dense)))
///   Ok(#(
///     vector_to_string(dense),
///     half_vector_to_string(compact),
///     half_vector_to_list(compact),
///   ))
/// }
/// ```
pub fn list_to_half_vector(
  floats: List(Float),
) -> Result(HalfVector, VectorError) {
  serialize_floats(floats, TwoBytes, max_float2)
  |> result.map(HalfVector)
}

/// The floats of a half vector, in order.
///
/// ### Format a dense embedding at two precisions <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/embedding.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/vector.{
///   type VectorError, half_vector_to_list, half_vector_to_string,
///   list_to_half_vector, list_to_vector, vector_to_list, vector_to_string,
/// }
/// import gleam/result.{try}
///
/// /// Format a dense embedding at two precisions.
/// pub fn format_embedding() -> Result(#(String, String, List(Float)), VectorError) {
///   use dense <- try(list_to_vector([1.0, 0.0]))
///   use compact <- try(list_to_half_vector(vector_to_list(dense)))
///   Ok(#(
///     vector_to_string(dense),
///     half_vector_to_string(compact),
///     half_vector_to_list(compact),
///   ))
/// }
/// ```
pub fn half_vector_to_list(vector: HalfVector) -> List(Float) {
  deserialize_floats(vector.floats, TwoBytes, [])
}

/// Gets the number of dimensions of a half vector.
///
/// Returns the number of floats in the half vector.
///
/// ### Check the size of a half embedding <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/half_vector_size.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/vector.{type HalfVector, get_half_vector_dimensions}
///
/// /// True when a half vector has the size of the embeddings of the app.
/// pub fn is_half_embedding_size(vector: HalfVector, size: Int) -> Bool {
///   get_half_vector_dimensions(vector) == size
/// }
/// ```
pub fn get_half_vector_dimensions(vector: HalfVector) -> Int {
  byte_size(vector.floats) / 2
}

/// A sparse vector of `dimensions`, with the elements of the dict at their
/// 0-based indices. An element of zero is left out, as pgvector does.
///
/// ### Show the server text alongside the zero-based elements <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/sparse_embedding.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/vector.{
///   type SparseVectorError, dict_to_sparse_vector, sparse_vector_to_dict,
///   sparse_vector_to_string,
/// }
/// import gleam/dict.{from_list, to_list}
/// import gleam/result.{map}
///
/// /// Show the server text alongside the zero-based elements.
/// pub fn format_sparse_embedding() -> Result(
///   #(String, List(#(Int, Float))),
///   SparseVectorError,
/// ) {
///   use sparse <- map(dict_to_sparse_vector(3, from_list([#(1, 1.0)])))
///   #(sparse_vector_to_string(sparse), to_list(sparse_vector_to_dict(sparse)))
/// }
/// ```
pub fn dict_to_sparse_vector(
  dimensions: Int,
  elements: Dict(Int, Float),
) -> Result(SparseVector, SparseVectorError) {
  case has_invalid_dimensions(dimensions) {
    True -> Error(DimensionsOutOfRange(dimensions, max_sparse_dimensions))
    False -> serialize_sparse(dimensions, elements)
  }
}

/// The elements of a sparse vector that are not zero, by 0-based index.
///
/// ### Show the server text alongside the zero-based elements <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/sparse_embedding.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/vector.{
///   type SparseVectorError, dict_to_sparse_vector, sparse_vector_to_dict,
///   sparse_vector_to_string,
/// }
/// import gleam/dict.{from_list, to_list}
/// import gleam/result.{map}
///
/// /// Show the server text alongside the zero-based elements.
/// pub fn format_sparse_embedding() -> Result(
///   #(String, List(#(Int, Float))),
///   SparseVectorError,
/// ) {
///   use sparse <- map(dict_to_sparse_vector(3, from_list([#(1, 1.0)])))
///   #(sparse_vector_to_string(sparse), to_list(sparse_vector_to_dict(sparse)))
/// }
/// ```
pub fn sparse_vector_to_dict(vector: SparseVector) -> Dict(Int, Float) {
  zip(
    deserialize_indices(vector.indices, []),
    deserialize_floats(vector.floats, FourBytes, []),
  )
  |> from_list
}

/// Gets the number of dimensions of a sparse vector.
///
/// Returns the dimensions that the vector was made with, also the ones
/// that are zero.
///
/// ### Check the size of a sparse vector <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/sparse_vector_size.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/vector.{type SparseVector, get_sparse_vector_dimensions}
///
/// /// True when a sparse vector has the size of the vocabulary of the app.
/// pub fn is_vocabulary_size(vector: SparseVector, size: Int) -> Bool {
///   get_sparse_vector_dimensions(vector) == size
/// }
/// ```
pub fn get_sparse_vector_dimensions(vector: SparseVector) -> Int {
  vector.dimensions
}

/// The text of a vector, as pgvector writes it: `[1,2.5,0.1]`. Each
/// float has the fewest digits that read back as the same float of 4
/// bytes, so `0.1` is `0.1` and not `0.10000000149011612`.
///
/// ### Format a dense embedding at two precisions <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/embedding.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/vector.{
///   type VectorError, half_vector_to_list, half_vector_to_string,
///   list_to_half_vector, list_to_vector, vector_to_list, vector_to_string,
/// }
/// import gleam/result.{try}
///
/// /// Format a dense embedding at two precisions.
/// pub fn format_embedding() -> Result(#(String, String, List(Float)), VectorError) {
///   use dense <- try(list_to_vector([1.0, 0.0]))
///   use compact <- try(list_to_half_vector(vector_to_list(dense)))
///   Ok(#(
///     vector_to_string(dense),
///     half_vector_to_string(compact),
///     half_vector_to_list(compact),
///   ))
/// }
/// ```
pub fn vector_to_string(vector: Vector) -> String {
  format_floats_text(vector_to_list(vector))
}

/// The text of a half vector, as pgvector writes it: each float of 2 bytes
/// as the float of 4 bytes it is, so `0.1` is `0.099975586`.
///
/// ### Format a dense embedding at two precisions <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/embedding.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/vector.{
///   type VectorError, half_vector_to_list, half_vector_to_string,
///   list_to_half_vector, list_to_vector, vector_to_list, vector_to_string,
/// }
/// import gleam/result.{try}
///
/// /// Format a dense embedding at two precisions.
/// pub fn format_embedding() -> Result(#(String, String, List(Float)), VectorError) {
///   use dense <- try(list_to_vector([1.0, 0.0]))
///   use compact <- try(list_to_half_vector(vector_to_list(dense)))
///   Ok(#(
///     vector_to_string(dense),
///     half_vector_to_string(compact),
///     half_vector_to_list(compact),
///   ))
/// }
/// ```
pub fn half_vector_to_string(vector: HalfVector) -> String {
  format_floats_text(half_vector_to_list(vector))
}

/// The text of a sparse vector, as pgvector writes it: each element that
/// is not zero as its 1-based index and its float, then the dimensions,
/// as in `{1:1.5,3:2}/5`.
///
/// ### Show the server text alongside the zero-based elements <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/sparse_embedding.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/vector.{
///   type SparseVectorError, dict_to_sparse_vector, sparse_vector_to_dict,
///   sparse_vector_to_string,
/// }
/// import gleam/dict.{from_list, to_list}
/// import gleam/result.{map}
///
/// /// Show the server text alongside the zero-based elements.
/// pub fn format_sparse_embedding() -> Result(
///   #(String, List(#(Int, Float))),
///   SparseVectorError,
/// ) {
///   use sparse <- map(dict_to_sparse_vector(3, from_list([#(1, 1.0)])))
///   #(sparse_vector_to_string(sparse), to_list(sparse_vector_to_dict(sparse)))
/// }
/// ```
pub fn sparse_vector_to_string(vector: SparseVector) -> String {
  let elements =
    zip(
      deserialize_indices(vector.indices, []),
      deserialize_floats(vector.floats, FourBytes, []),
    )
    |> list.map(format_sparse_element_text)
    |> join(",")
  "{" <> elements <> "}/" <> to_string(vector.dimensions)
}

// --- The binary forms, for the codecs ---------------------------------------

/// The floats of a vector, 4 bytes each.
@internal
pub fn get_vector_bytes(vector: Vector) -> BitArray {
  vector.floats
}

/// The vector of packed floats of 4 bytes, if each is finite.
@internal
pub fn create_vector_from_bytes(floats: BitArray) -> Result(Vector, Nil) {
  validate_floats(floats, FourBytes) |> replace(Vector(floats))
}

/// The floats of a half vector, 2 bytes each.
@internal
pub fn get_half_vector_bytes(vector: HalfVector) -> BitArray {
  vector.floats
}

/// The half vector of packed floats of 2 bytes, if each is finite.
@internal
pub fn create_half_vector_from_bytes(
  floats: BitArray,
) -> Result(HalfVector, Nil) {
  validate_floats(floats, TwoBytes) |> replace(HalfVector(floats))
}

/// The dimensions, the indices (4 bytes each) and the floats (4 bytes
/// each) of a sparse vector.
@internal
pub fn get_sparse_vector_parts(
  vector: SparseVector,
) -> #(Int, BitArray, BitArray) {
  #(vector.dimensions, vector.indices, vector.floats)
}

/// The sparse vector of its parts, if the indices go up and are less than
/// the dimensions, and the floats are finite.
@internal
pub fn create_sparse_vector(
  dimensions: Int,
  indices: BitArray,
  floats: BitArray,
) -> Result(SparseVector, Nil) {
  use Nil <- try(validate_indices(indices, -1, dimensions))
  validate_floats(floats, FourBytes)
  |> replace(SparseVector(dimensions, indices, floats))
}

fn serialize_sparse(
  dimensions: Int,
  elements: Dict(Int, Float),
) -> Result(SparseVector, SparseVectorError) {
  use #(count, indices, floats) <- try(
    to_list(elements)
    |> sort(fn(left, right) { compare(left.0, right.0) })
    |> try_fold(#(0, <<>>, <<>>), fn(packed, element) {
      append_sparse_element(packed, element, dimensions)
    }),
  )
  case count > max_sparse_elements {
    True -> Error(TooManyElements(count, max_sparse_elements))
    False -> Ok(SparseVector(dimensions, indices, floats))
  }
}

fn format_floats_text(floats: List(Float)) -> String {
  "[" <> join(list.map(floats, format_float4_text), ",") <> "]"
}

fn format_sparse_element_text(element: #(Int, Float)) -> String {
  let #(index, value) = element
  to_string(index + 1) <> ":" <> format_float4_text(value)
}

fn validate_indices(
  bits: BitArray,
  previous: Int,
  dimensions: Int,
) -> Result(Nil, Nil) {
  case bits {
    <<>> -> Ok(Nil)
    <<index:size(32), rest:bits>> if index > previous && index < dimensions ->
      validate_indices(rest, index, dimensions)
    _ -> Error(Nil)
  }
}

fn serialize_floats(
  floats: List(Float),
  size: FloatSize,
  maximum: Float,
) -> Result(BitArray, VectorError) {
  let dimensions = length(floats)
  serialize_vector_values(dimensions, floats, size, maximum)
}

fn get_append_float(
  packed: BitArray,
  value: Float,
  position: Int,
  size: FloatSize,
  maximum: Float,
) -> Result(BitArray, VectorError) {
  case get_float_bits(value, size) {
    Ok(bits) -> Ok(<<packed:bits, bits:bits>>)
    Error(Nil) -> Error(FloatTooLarge(position, value, maximum))
  }
}

// The float as a float of `size`, rounded to the nearest one. A float
// larger than the largest finite float of `size` is an error, as pgvector
// refuses it. A Gleam float on the BEAM is never NaN or infinity.
fn get_float_bits(value: Float, size: FloatSize) -> Result(BitArray, Nil) {
  case size, is_float2_overflow(value) {
    TwoBytes, True -> Error(Nil)
    TwoBytes, False -> Ok(<<value:float-size(16)>>)
    FourBytes, _ -> get_four_byte_float_bits(value)
  }
}

fn get_four_byte_float_bits(value: Float) -> Result(BitArray, Nil) {
  case is_float4_overflow(value) {
    True -> Error(Nil)
    False -> Ok(<<value:float-size(32)>>)
  }
}

fn validate_floats(bits: BitArray, size: FloatSize) -> Result(Nil, Nil) {
  case size, bits {
    _, <<>> -> Ok(Nil)
    TwoBytes, <<_:float-size(16), rest:bits>> -> validate_floats(rest, size)
    FourBytes, <<_:float-size(32), rest:bits>> -> validate_floats(rest, size)
    TwoBytes, _ | FourBytes, _ -> Error(Nil)
  }
}

fn deserialize_floats(
  bits: BitArray,
  size: FloatSize,
  floats: List(Float),
) -> List(Float) {
  case size, bits {
    TwoBytes, <<value:float-size(16), rest:bits>>
    | FourBytes, <<value:float-size(32), rest:bits>>
    -> deserialize_floats(rest, size, [value, ..floats])
    TwoBytes, _ | FourBytes, _ -> reverse(floats)
  }
}

fn deserialize_indices(bits: BitArray, indices: List(Int)) -> List(Int) {
  case bits {
    <<index:32, rest:bits>> -> deserialize_indices(rest, [index, ..indices])
    _ -> reverse(indices)
  }
}

fn append_sparse_element(
  packed: #(Int, BitArray, BitArray),
  element: #(Int, Float),
  dimensions,
) {
  let #(count, indices, floats) = packed
  let #(index, value) = element
  append_indexed_value(index, dimensions, value, packed, count, indices, floats)
}

fn append_float(packed, value, position, size, maximum) {
  use packed <- try(packed)
  get_append_float(packed, value, position, size, maximum)
}

fn has_invalid_dimensions(dimensions: Int) -> Bool {
  dimensions < 1 || dimensions > max_sparse_dimensions
}

fn serialize_vector_values(
  dimensions: Int,
  floats: List(Float),
  size: FloatSize,
  maximum: Float,
) {
  case dimensions {
    0 -> Error(NoDimensions)
    _ if dimensions > max_vector_dimensions ->
      Error(TooManyDimensions(dimensions, max_vector_dimensions))
    _ ->
      index_fold(floats, Ok(<<>>), fn(packed, value, position) {
        append_float(packed, value, position, size, maximum)
      })
  }
}

fn is_float2_overflow(value: Float) -> Bool {
  value >. max_float2 || value <. 0.0 -. max_float2
}

fn is_float4_overflow(value: Float) -> Bool {
  value >. max_float4 || value <. 0.0 -. max_float4
}

fn has_invalid_index(index: Int, dimensions: Int) -> Bool {
  index < 0 || index >= dimensions
}

fn append_indexed_value(
  index: Int,
  dimensions: Int,
  value: Float,
  packed: #(Int, BitArray, BitArray),
  count: Int,
  indices: BitArray,
  floats: BitArray,
) {
  case has_invalid_index(index, dimensions), get_float_bits(value, FourBytes) {
    True, _ -> Error(IndexOutOfRange(index, dimensions))
    False, Error(Nil) -> Error(ElementTooLarge(index, value, max_float4))
    // 0.0 and -0.0
    False, Ok(<<_:1, 0:31>>) -> Ok(packed)
    False, Ok(bits) ->
      Ok(#(count + 1, <<indices:bits, index:32>>, <<floats:bits, bits:bits>>))
  }
}
