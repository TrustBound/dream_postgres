//// The codec of an array: PostgreSQL's binary array format
//// (`array_send` and `array_recv` in PostgreSQL's source) and the text form
//// `{a,"b c",NULL}`. `dream_postgres/codec.array` gives it to a program.
////
//// This module is internal to Dream Postgres.

import dream_postgres/internal/codec/codec_type.{
  type Codec, type Origin, type ReadIssue, ListOrigin, NotSameType, accepts,
  coerce, decode, encode, format, get_gleam_type, name, new, read,
  wrapped_reading,
}
import dream_postgres/internal/codec/value_reading.{
  type DecodeIssue, type TypeLookup, Malformed, NullValue, serialize_utf8_text,
}
import dream_postgres/internal/driver/message.{BinaryFormat, TextFormat}
import dream_postgres/raw.{
  type Cell, type TypeDescription, Array, Base, Binary, Composite, Domain, Enum,
  Multirange, Null, Pseudo, Range, Text,
}
import gleam/bit_array.{append, byte_size, concat, from_string}
import gleam/dynamic.{type Dynamic}
import gleam/int.{to_string}
import gleam/list.{contains, fold, intersperse, map, reverse, try_map}
import gleam/option.{type Option, None, Some}
import gleam/result.{map_error, replace_error, try}
import gleam/string.{drop_end, ends_with, to_graphemes, trim}

/// The codec of an array whose elements have the codec `element`.
pub fn array(element: Codec(a)) -> Codec(List(a)) {
  new(
    name: "array of " <> name(element),
    gleam_type: "List(" <> get_gleam_type(element) <> ")",
    format: format(element),
    accepts: fn(description, lookup) {
      is_array_compatible(element, description, lookup)
    },
    encode: fn(values, description, lookup) {
      serialize_array(values, description, lookup, element)
    },
    decode: fn(value, description, lookup) {
      deserialize_array(value, description, lookup, element)
    },
    placeholder: [],
    reading: wrapped_reading(element, ListOrigin, fn(content, origin) {
      parse_array(element, content, origin)
    }),
  )
}

fn parse_array(
  element: Codec(a),
  content: Dynamic,
  origin: Origin,
) -> Result(List(a), ReadIssue) {
  case origin {
    ListOrigin(element: element_origin) ->
      coerce(content)
      |> try_map(read(element, _, element_origin))
    _ -> Error(NotSameType)
  }
}

fn is_array_compatible(
  element: Codec(a),
  description: TypeDescription,
  lookup: TypeLookup,
) -> Bool {
  case description.kind {
    Array(element_type_id:) ->
      is_element_type_accepted(element, element_type_id, lookup)
    Base
    | Enum(..)
    | Composite(..)
    | Domain(..)
    | Range(..)
    | Multirange(..)
    | Pseudo -> False
  }
}

fn is_element_type_accepted(
  element: Codec(a),
  element_type_id: Int,
  lookup: TypeLookup,
) -> Bool {
  case lookup(element_type_id) {
    Ok(element_type) -> accepts(element, element_type, lookup)
    Error(Nil) -> False
  }
}

fn get_array_element_type(
  description: TypeDescription,
  lookup: TypeLookup,
) -> Result(TypeDescription, String) {
  case description.kind {
    Array(element_type_id:) ->
      lookup(element_type_id)
      |> replace_error(
        "the element type " <> to_string(element_type_id) <> " is unknown",
      )
    Base
    | Enum(..)
    | Composite(..)
    | Domain(..)
    | Range(..)
    | Multirange(..)
    | Pseudo -> Error(description.name <> " is not an array type")
  }
}

// --- The array formats ---------------------------------------------------------

// The binary form of an array: the number of dimensions, a flag for NULL
// elements, the element type's OID, then for each dimension its size and
// lower bound, then each element as a length (-1 for NULL) and its bytes.
fn serialize_binary_array(
  element: Codec(a),
  values: List(a),
  array_type: TypeDescription,
  element_type: TypeDescription,
  lookup: TypeLookup,
) -> Result(Cell, String) {
  use cells <- try(
    try_map(values, fn(value) { encode(element, value, element_type, lookup) }),
  )
  let has_null = case contains(cells, Null) {
    True -> 1
    False -> 0
  }
  use get_lower_bound <- try(get_lower_bound(array_type, cells, has_null))
  let header =
    serialize_array_header(cells, element_type, has_null, get_lower_bound)
  Ok(Binary(fold(cells, header, append_element)))
}

// An array counts from 1. The vector types int2vector and oidvector count
// from 0, and their receive functions take only one dimension, with no
// NULL element.
fn get_lower_bound(
  array_type: TypeDescription,
  cells: List(Cell),
  has_null: Int,
) -> Result(Int, String) {
  case is_base_vector(array_type), cells, has_null {
    False, _, _ -> Ok(1)
    True, [], _ ->
      Error(array_type.name <> " cannot be empty in the binary format")
    True, _, 1 -> Error(array_type.name <> " cannot hold a NULL element")
    True, _, _ -> Ok(0)
  }
}

fn is_base_vector(array_type: TypeDescription) -> Bool {
  array_type.schema == "pg_catalog" && { has_vector_name(array_type) }
}

fn get_binary_element(cell: Cell) -> BitArray {
  case cell {
    Null -> <<-1:size(32)>>
    Binary(bytes:) | Text(bytes:) -> <<
      { byte_size(bytes) }:size(32),
      bytes:bits,
    >>
  }
}

fn deserialize_binary_array(
  element: Codec(a),
  bytes: BitArray,
  element_type: TypeDescription,
  lookup: TypeLookup,
) -> Result(List(a), DecodeIssue) {
  case bytes {
    <<0:size(32), _flags:size(32), _element_type_id:size(32)>> -> Ok([])
    <<
      1:size(32),
      _flags:size(32),
      _element_type_id:size(32),
      count:size(32),
      _lower_bound:signed-size(32),
      elements:bits,
    >> ->
      deserialize_binary_elements(
        element,
        elements,
        count,
        element_type,
        lookup,
        [],
      )
    <<dimensions:size(32), _:bits>> ->
      Error(Malformed(
        "the array has "
        <> to_string(dimensions)
        <> " dimensions, and a List holds one",
      ))
    _ -> Error(Malformed("the array's header is cut short"))
  }
}

fn deserialize_binary_elements(
  element: Codec(a),
  bytes: BitArray,
  remaining: Int,
  element_type: TypeDescription,
  lookup: TypeLookup,
  decoded: List(a),
) -> Result(List(a), DecodeIssue) {
  case remaining, bytes {
    0, <<>> -> Ok(reverse(decoded))
    0, _ -> Error(Malformed("the array has bytes after its last element"))
    _, <<-1:signed-size(32), rest:bits>> ->
      deserialize_binary_element(
        element,
        Null,
        rest,
        remaining,
        element_type,
        lookup,
        decoded,
      )
    _, <<length:size(32), item:bytes-size(length), rest:bits>> ->
      deserialize_binary_element(
        element,
        Binary(item),
        rest,
        remaining,
        element_type,
        lookup,
        decoded,
      )
    _, _ -> Error(Malformed("the array's elements are cut short"))
  }
}

fn deserialize_binary_element(
  element: Codec(a),
  cell: Cell,
  rest: BitArray,
  remaining: Int,
  element_type: TypeDescription,
  lookup: TypeLookup,
  decoded: List(a),
) -> Result(List(a), DecodeIssue) {
  use value <- try(decode(element, cell, element_type, lookup))
  deserialize_binary_elements(
    element,
    rest,
    remaining - 1,
    element_type,
    lookup,
    [value, ..decoded],
  )
}

// The text form of an array: `{a,"b c",NULL}`. Each element is quoted, with
// each backslash and quote escaped, so no element needs other checks.
fn serialize_text_array(
  element: Codec(a),
  values: List(a),
  element_type: TypeDescription,
  lookup: TypeLookup,
) -> Result(Cell, String) {
  use cells <- try(
    try_map(values, fn(value) { encode(element, value, element_type, lookup) }),
  )
  let items = map(cells, get_text_array_item)
  Ok(
    Text(<<
      "{":utf8,
      { concat(intersperse(items, <<",":utf8>>)) }:bits,
      "}":utf8,
    >>),
  )
}

fn get_text_array_item(cell: Cell) -> BitArray {
  case cell {
    Null -> <<"NULL":utf8>>
    Binary(bytes:) | Text(bytes:) -> <<
      "\"":utf8,
      { serialize_escaped_bytes(bytes, <<>>) }:bits,
      "\"":utf8,
    >>
  }
}

fn serialize_escaped_bytes(bytes: BitArray, escaped: BitArray) -> BitArray {
  case bytes {
    <<"\\":utf8, rest:bits>> ->
      serialize_escaped_bytes(rest, <<escaped:bits, "\\\\":utf8>>)
    <<"\"":utf8, rest:bits>> ->
      serialize_escaped_bytes(rest, <<escaped:bits, "\\\"":utf8>>)
    <<byte, rest:bits>> -> serialize_escaped_bytes(rest, <<escaped:bits, byte>>)
    // The end of the bytes.
    _ -> escaped
  }
}

fn deserialize_text_array(
  element: Codec(a),
  bytes: BitArray,
  element_type: TypeDescription,
  lookup: TypeLookup,
) -> Result(List(a), DecodeIssue) {
  use text <- try(serialize_utf8_text(bytes))
  use items <- try(parse_text_array(text))
  try_map(items, deserialize_item(_, element, element_type, lookup))
}

// Reads a one-dimensional array literal into its elements: `None` for an
// unquoted NULL, and the text of every other element.
fn parse_text_array(text: String) -> Result(List(Option(String)), DecodeIssue) {
  case text {
    "{}" -> Ok([])
    "{" <> body -> parse_array_body(body)
    _ -> Error(Malformed("the array text does not start with a brace"))
  }
}

fn parse_array_body(body: String) -> Result(List(Option(String)), DecodeIssue) {
  case ends_with(body, "}") {
    True -> parse_items(to_graphemes(drop_end(body, 1)), [])
    False -> Error(Malformed("the array text has no closing brace"))
  }
}

fn parse_items(
  characters: List(String),
  items: List(Option(String)),
) -> Result(List(Option(String)), DecodeIssue) {
  case characters {
    ["{", ..] ->
      Error(Malformed(
        "the array has more than one dimension, and a List holds one",
      ))
    ["\"", ..rest] -> parse_quoted_item(rest, items)
    _ -> parse_plain_item(characters, items)
  }
}

fn parse_unquoted_item(item: String) -> Option(String) {
  case trim(item) {
    "NULL" -> None
    other -> Some(other)
  }
}

fn parse_final_item(
  after: List(String),
  items: List(Option(String)),
) -> Result(List(Option(String)), DecodeIssue) {
  case after {
    [] -> Ok(reverse(items))
    [",", ..rest] -> parse_items(rest, items)
    _ ->
      Error(Malformed("the array text has a character after a quoted element"))
  }
}

fn parse_quoted(
  characters: List(String),
  item: String,
) -> Result(#(String, List(String)), DecodeIssue) {
  case characters {
    ["\\", escaped, ..rest] -> parse_quoted(rest, item <> escaped)
    ["\"", ..rest] -> Ok(#(item, rest))
    [character, ..rest] -> parse_quoted(rest, item <> character)
    [] -> Error(Malformed("the array text has a quote that does not close"))
  }
}

fn parse_unquoted(
  characters: List(String),
  item: String,
) -> #(String, List(String)) {
  case characters {
    [",", ..] | [] -> #(item, characters)
    ["\\", escaped, ..rest] -> parse_unquoted(rest, item <> escaped)
    [character, ..rest] -> parse_unquoted(rest, item <> character)
  }
}

fn serialize_array(values, description, lookup, element) {
  use element_type <- try(get_array_element_type(description, lookup))
  case format(element) {
    BinaryFormat ->
      serialize_binary_array(element, values, description, element_type, lookup)
    TextFormat -> serialize_text_array(element, values, element_type, lookup)
  }
}

fn deserialize_array(value, description, lookup, element) {
  use element_type <- try(
    get_array_element_type(description, lookup)
    |> map_error(Malformed),
  )
  deserialize_array_cell(value, element, element_type, lookup)
}

fn append_element(bytes, cell) {
  append(bytes, get_binary_element(cell))
}

fn deserialize_item(item, element, element_type, lookup) {
  let cell = case item {
    None -> Null
    Some(item_text) -> Text(from_string(item_text))
  }
  decode(element, cell, element_type, lookup)
}

fn serialize_array_header(
  cells: List(Cell),
  element_type: TypeDescription,
  has_null: Int,
  get_lower_bound: Int,
) {
  case cells {
    [] -> <<0:size(32), 0:size(32), element_type.id:size(32)>>
    _ -> <<
      1:size(32),
      has_null:size(32),
      element_type.id:size(32),
      { list.length(cells) }:size(32),
      get_lower_bound:size(32),
    >>
  }
}

fn has_vector_name(array_type: TypeDescription) -> Bool {
  array_type.name == "int2vector" || array_type.name == "oidvector"
}

fn parse_quoted_item(rest: List(String), items: List(Option(String))) {
  use #(item, after) <- try(parse_quoted(rest, ""))
  parse_final_item(after, [Some(item), ..items])
}

fn parse_plain_item(characters: List(String), items: List(Option(String))) {
  let #(item, after) = parse_unquoted(characters, "")
  parse_final_item(after, [parse_unquoted_item(item), ..items])
}

fn deserialize_array_cell(
  value: Cell,
  element: Codec(a),
  element_type: TypeDescription,
  lookup: fn(Int) -> Result(TypeDescription, Nil),
) {
  case value {
    Null -> Error(NullValue)
    Binary(bytes:) ->
      deserialize_binary_array(element, bytes, element_type, lookup)
    Text(bytes:) -> deserialize_text_array(element, bytes, element_type, lookup)
  }
}
