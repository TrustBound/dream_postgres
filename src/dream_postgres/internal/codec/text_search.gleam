//// The codecs of `tsvector` and `tsquery`, in PostgreSQL's binary formats
//// (`tsvectorsend` and `tsquerysend` in PostgreSQL's source):
////
//// - `tsvector`: the number of lexemes (32 bits), then each lexeme as its
////   text ended by a 0 byte, the number of positions (16 bits), and each
////   position (16 bits): the weight in the top 2 bits (3 for A, 2 for B, 1
////   for C, 0 for D) and the position in the low 14 bits.
//// - `tsquery`: the number of items (32 bits), then the items in prefix
////   order, each operator before its right operand and then its left
////   operand. A word is 1, its weights (8 for A, 4 for B, 2 for C, 1 for
////   D, 0 for any), 1 for a prefix match or 0, then its text ended by a 0
////   byte. An operator is 2, then 1 for NOT, 2 for AND, 3 for OR or 4 for
////   a phrase, and for a phrase its distance (16 bits).

import dream_postgres/internal/codec/value_reading.{
  type DecodeIssue, type TypeLookup, Malformed, create_size_error, is_base,
  serialize_binary_bytes, serialize_utf8_text,
}
import dream_postgres/raw.{type Cell, type TypeDescription, Binary}
import dream_postgres/text_search.{
  type Lexeme, type TsQuery, type TsVector, type Weight, And, EmptyQuery, Lexeme,
  Not, Or, Phrase, Term, WeightA, WeightB, WeightC, WeightD,
}
import gleam/bit_array.{byte_size, from_string}
import gleam/int.{bitwise_and, bitwise_or, to_string}
import gleam/list.{filter_map, fold, length, reverse, try_fold}
import gleam/result.{try}
import gleam/set.{type Set, contains, insert, new}

// The limits PostgreSQL's receive functions check.
const max_word_bytes = 2047

const max_positions = 256

const max_position = 16_383

const max_phrase_distance = 16_384

// --- tsvector -------------------------------------------------------------------

pub fn is_text_search_vector_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["tsvector"])
}

pub fn serialize_text_search_vector(
  value: TsVector,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  use #(body, _words) <- try(try_fold(value, #(<<>>, new()), serialize_lexeme))
  Ok(Binary(<<{ length(value) }:size(32), body:bits>>))
}

pub fn deserialize_text_search_vector(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(TsVector, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  case bytes {
    <<count:size(32), rest:bits>> -> deserialize_lexemes(rest, count, [])
    _ -> Error(create_size_error(description, bytes))
  }
}

// --- tsquery --------------------------------------------------------------------

pub fn is_text_search_query_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["tsquery"])
}

pub fn serialize_text_search_query(
  value: TsQuery,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  case value {
    EmptyQuery -> Ok(Binary(<<0:size(32)>>))
    _ -> serialize_query_items(value)
  }
}

pub fn deserialize_text_search_query(
  value: Cell,
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(TsQuery, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  deserialize_query_bytes(bytes, description)
}

fn serialize_lexeme(
  encoded: #(BitArray, Set(String)),
  lexeme: Lexeme,
) -> Result(#(BitArray, Set(String)), String) {
  let #(body, words) = encoded
  use word <- try(serialize_word_bytes(lexeme.word))
  use Nil <- try(case contains(words, lexeme.word) {
    True -> Error("the lexeme " <> lexeme.word <> " is in the vector twice")
    False -> Ok(Nil)
  })
  use Nil <- try(serialize_positions(lexeme))
  use #(positions, _last) <- try(
    try_fold(lexeme.positions, #(<<>>, 0), fn(packed, position) {
      serialize_position(packed, position, lexeme.word)
    }),
  )
  Ok(#(
    <<
      body:bits,
      word:bits,
      0,
      { length(lexeme.positions) }:size(16),
      positions:bits,
    >>,
    insert(words, lexeme.word),
  ))
}

fn serialize_position(
  packed: #(BitArray, Int),
  position: #(Int, Weight),
  word: String,
) -> Result(#(BitArray, Int), String) {
  let #(bytes, last) = packed
  let #(number, weight) = position
  serialize_position_number(number, last, word, bytes, weight)
}

fn get_position_weight(weight: Weight) -> Int {
  case weight {
    WeightA -> 3
    WeightB -> 2
    WeightC -> 1
    WeightD -> 0
  }
}

fn parse_positions(
  word: String,
  bytes: BitArray,
) -> Result(#(List(#(Int, Weight)), BitArray), DecodeIssue) {
  case bytes {
    <<count:size(16), rest:bits>> -> deserialize_positions(rest, count, [])
    _ -> Error(Malformed("the lexeme " <> word <> " is cut short"))
  }
}

fn deserialize_lexemes(
  bytes: BitArray,
  remaining: Int,
  lexemes: List(Lexeme),
) -> Result(TsVector, DecodeIssue) {
  case remaining, bytes {
    0, <<>> -> Ok(reverse(lexemes))
    0, _ -> Error(Malformed("the vector has bytes after its last lexeme"))
    _, _ -> deserialize_lexeme(bytes, remaining, lexemes)
  }
}

fn deserialize_positions(
  bytes: BitArray,
  remaining: Int,
  positions: List(#(Int, Weight)),
) -> Result(#(List(#(Int, Weight)), BitArray), DecodeIssue) {
  case remaining, bytes {
    0, _ -> Ok(#(reverse(positions), bytes))
    _, <<weight:size(2), number:size(14), rest:bits>> ->
      deserialize_positions(rest, remaining - 1, [
        #(number, get_weight_of_position(weight)),
        ..positions
      ])
    _, _ -> Error(Malformed("the positions are cut short"))
  }
}

fn get_weight_of_position(bits: Int) -> Weight {
  case bits {
    3 -> WeightA
    2 -> WeightB
    1 -> WeightC
    _ -> WeightD
  }
}

fn serialize_query_items(value: TsQuery) -> Result(Cell, String) {
  use #(items, count) <- try(serialize_items(value))
  Ok(Binary(<<count:size(32), items:bits>>))
}

// The items of the query in prefix order, and how many there are.
fn serialize_items(query: TsQuery) -> Result(#(BitArray, Int), String) {
  case query {
    EmptyQuery ->
      Error("an empty query can only be the whole query, not a part of one")
    Term(word:, weights:, prefix:) -> serialize_term(word, weights, prefix)
    Not(operand) -> serialize_negation(operand)
    And(left, right) -> serialize_operator(<<2, 2>>, left, right)
    Or(left, right) -> serialize_operator(<<2, 3>>, left, right)
    Phrase(distance:, left:, right:) -> serialize_phrase(distance, left, right)
  }
}

fn serialize_term(
  word: String,
  weights: List(Weight),
  prefix: Bool,
) -> Result(#(BitArray, Int), String) {
  use bytes <- try(serialize_word_bytes(word))
  let weight_bits = fold(weights, 0, add_weight)
  Ok(#(<<1, weight_bits, get_prefix_flag(prefix), bytes:bits, 0>>, 1))
}

fn get_prefix_flag(prefix: Bool) -> Int {
  case prefix {
    True -> 1
    False -> 0
  }
}

fn serialize_phrase(
  distance: Int,
  left: TsQuery,
  right: TsQuery,
) -> Result(#(BitArray, Int), String) {
  case has_invalid_distance(distance) {
    True ->
      Error(
        "the phrase distance "
        <> to_string(distance)
        <> " is outside 0 to "
        <> to_string(max_phrase_distance),
      )
    False -> serialize_operator(<<2, 4, distance:size(16)>>, left, right)
  }
}

fn serialize_operator(
  operator: BitArray,
  left: TsQuery,
  right: TsQuery,
) -> Result(#(BitArray, Int), String) {
  use #(right_items, right_count) <- try(serialize_items(right))
  use #(left_items, left_count) <- try(serialize_items(left))
  Ok(#(
    <<operator:bits, right_items:bits, left_items:bits>>,
    1 + right_count + left_count,
  ))
}

fn get_query_weight(weight: Weight) -> Int {
  case weight {
    WeightA -> 8
    WeightB -> 4
    WeightC -> 2
    WeightD -> 1
  }
}

fn deserialize_whole_query(items: BitArray) -> Result(TsQuery, DecodeIssue) {
  use #(query, rest) <- try(deserialize_item(items))
  case rest {
    <<>> -> Ok(query)
    _ -> Error(Malformed("the query has bytes after its last item"))
  }
}

fn deserialize_item(
  bytes: BitArray,
) -> Result(#(TsQuery, BitArray), DecodeIssue) {
  case bytes {
    <<1, weight_bits, get_prefix_flag, rest:bits>> ->
      deserialize_term(rest, weight_bits, get_prefix_flag)
    <<2, 1, rest:bits>> -> deserialize_negation(rest)
    <<2, 2, rest:bits>> -> deserialize_operands(rest, And)
    <<2, 3, rest:bits>> -> deserialize_operands(rest, Or)
    <<2, 4, distance:size(16), rest:bits>> ->
      deserialize_operands(rest, fn(left, right) {
        Phrase(distance:, left:, right:)
      })
    _ -> Error(Malformed("the query has an item of an unknown kind"))
  }
}

fn deserialize_operands(
  bytes: BitArray,
  make: fn(TsQuery, TsQuery) -> TsQuery,
) -> Result(#(TsQuery, BitArray), DecodeIssue) {
  use #(right, rest) <- try(deserialize_item(bytes))
  use #(left, rest) <- try(deserialize_item(rest))
  Ok(#(make(left, right), rest))
}

fn get_query_weights(bits: Int) -> List(Weight) {
  [#(8, WeightA), #(4, WeightB), #(2, WeightC), #(1, WeightD)]
  |> filter_map(get_set_weight(_, bits))
}

// --- Words ------------------------------------------------------------------------

// The bytes of a word, which PostgreSQL ends with a 0 byte: so the word
// cannot hold one, cannot be empty, and has at most 2047 bytes.
fn serialize_word_bytes(word: String) -> Result(BitArray, String) {
  let bytes = from_string(word)
  validate_word_bytes(bytes, word)
}

fn has_zero_byte(bytes: BitArray) -> Bool {
  case bytes {
    <<0, _:bits>> -> True
    <<_, rest:bits>> -> has_zero_byte(rest)
    _ -> False
  }
}

// Reads the bytes up to the next 0 byte, as UTF-8 text.
fn parse_word(
  bytes: BitArray,
  word: BitArray,
) -> Result(#(String, BitArray), DecodeIssue) {
  case bytes {
    <<0, rest:bits>> -> parse_word_end(word, rest)
    <<byte, rest:bits>> -> parse_word(rest, <<word:bits, byte>>)
    _ -> Error(Malformed("a word has no 0 byte at its end"))
  }
}

fn add_weight(bits, weight) {
  bitwise_or(bits, get_query_weight(weight))
}

fn get_set_weight(flag: #(Int, Weight), bits) {
  case bitwise_and(bits, flag.0) {
    0 -> Error(Nil)
    _ -> Ok(flag.1)
  }
}

fn deserialize_query_bytes(bytes: BitArray, description: TypeDescription) {
  case bytes {
    <<0:size(32)>> -> Ok(EmptyQuery)
    <<_count:size(32), items:bits>> -> deserialize_whole_query(items)
    _ -> Error(create_size_error(description, bytes))
  }
}

fn serialize_positions(lexeme: Lexeme) {
  case length(lexeme.positions) > max_positions {
    True ->
      Error(
        "the lexeme "
        <> lexeme.word
        <> " has more than "
        <> to_string(max_positions)
        <> " positions",
      )
    False -> Ok(Nil)
  }
}

fn has_invalid_position(number: Int) -> Bool {
  number < 1 || number > max_position
}

fn serialize_position_number(
  number: Int,
  last: Int,
  word: String,
  bytes: BitArray,
  weight: Weight,
) {
  case has_invalid_position(number), number <= last {
    True, _ ->
      Error(
        "the position "
        <> to_string(number)
        <> " of "
        <> word
        <> " is outside 1 to "
        <> to_string(max_position),
      )
    False, True ->
      Error("the positions of " <> word <> " must go up, each once")
    False, False ->
      Ok(#(
        <<bytes:bits, get_position_weight(weight):size(2), number:size(14)>>,
        number,
      ))
  }
}

fn deserialize_lexeme(bytes: BitArray, remaining: Int, lexemes: List(Lexeme)) {
  use #(word, rest) <- try(parse_word(bytes, <<>>))
  use #(positions, rest) <- try(parse_positions(word, rest))
  deserialize_lexemes(rest, remaining - 1, [Lexeme(word, positions), ..lexemes])
}

fn serialize_negation(operand: TsQuery) {
  use #(items, count) <- try(serialize_items(operand))
  Ok(#(<<2, 1, items:bits>>, count + 1))
}

fn has_invalid_distance(distance: Int) -> Bool {
  distance < 0 || distance > max_phrase_distance
}

fn deserialize_term(rest: BitArray, weight_bits: Int, get_prefix_flag: Int) {
  use #(word, rest) <- try(parse_word(rest, <<>>))
  Ok(#(
    Term(
      word:,
      weights: get_query_weights(weight_bits),
      prefix: get_prefix_flag != 0,
    ),
    rest,
  ))
}

fn deserialize_negation(rest: BitArray) {
  use #(operand, rest) <- try(deserialize_item(rest))
  Ok(#(Not(operand), rest))
}

fn validate_word_bytes(bytes: BitArray, word: String) {
  case byte_size(bytes), has_zero_byte(bytes) {
    0, _ -> Error("a lexeme or a query word cannot be empty")
    size, _ if size > max_word_bytes ->
      Error(
        "the word "
        <> word
        <> " is longer than "
        <> to_string(max_word_bytes)
        <> " bytes",
      )
    _, True -> Error("a lexeme or a query word cannot hold a 0 byte")
    _, False -> Ok(bytes)
  }
}

fn parse_word_end(word: BitArray, rest: BitArray) {
  use text <- try(serialize_utf8_text(word))
  Ok(#(text, rest))
}
