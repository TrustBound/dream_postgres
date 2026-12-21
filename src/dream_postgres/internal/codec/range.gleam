//// The codecs of ranges and multiranges of any element type.
////
//// A range of an element with a binary codec uses PostgreSQL's binary
//// format: a flags byte (1 empty, 2 lower bound inclusive, 4 upper bound
//// inclusive, 8 no lower bound, 16 no upper bound), then each bound that
//// exists as a length (32 bits) and the element's bytes. A multirange is
//// the number of ranges (32 bits), then each range as a length and its
//// bytes.
////
//// A range of an element with a text codec, such as a custom codec, uses
//// the text format: `empty`, or `[lower,upper)` with each bound quoted, and
//// a multirange is `{[1,3),[5,7)}`.

import dream_postgres/internal/codec/codec_type.{
  type Codec, type Origin, type ReadIssue, ListOrigin, NotSameType, RangeOrigin,
  accepts, coerce, decode, encode, format, get_gleam_type, name, new, read,
  wrapped_reading,
}
import dream_postgres/internal/codec/value_reading.{
  type DecodeIssue, type TypeLookup, Malformed, NullValue, serialize_utf8_text,
}
import dream_postgres/internal/driver/message.{BinaryFormat, TextFormat}
import dream_postgres/range.{
  type Bound, type Range, EmptyRange, Exclusive, Inclusive, Range, Unbounded,
}
import dream_postgres/raw.{
  type Cell, type TypeDescription, Array, Base, Binary, Composite, Domain, Enum,
  Multirange, Null, Pseudo, Range as RangeKind, Text,
}
import gleam/bit_array.{byte_size, concat, from_string}
import gleam/dynamic.{type Dynamic}
import gleam/int.{bitwise_and, bitwise_or, to_string}
import gleam/list.{fold, intersperse, reverse, try_map}
import gleam/result.{map, map_error, replace_error, try, unwrap}
import gleam/string.{lowercase, to_graphemes, trim}

const empty_flag = 1

const lower_inclusive_flag = 2

const upper_inclusive_flag = 4

const no_lower_flag = 8

const no_upper_flag = 16

// A range literal, read: each bound's text, or Error(Nil) for no bound.
type ParsedRange {
  ParsedRange(
    lower_inclusive: Bool,
    lower: Result(String, Nil),
    upper: Result(String, Nil),
    upper_inclusive: Bool,
  )
}

/// A codec of a range of the element codec's type.
pub fn range(element: Codec(a)) -> Codec(Range(a)) {
  new(
    name: "range of " <> name(element),
    gleam_type: "Range(" <> get_gleam_type(element) <> ")",
    format: format(element),
    accepts: fn(description, lookup) {
      is_compatible_range(description, lookup, element)
    },
    encode: fn(value, description, lookup) {
      serialize_range(value, description, lookup, element)
    },
    decode: fn(value, description, lookup) {
      deserialize_range(value, description, lookup, element)
    },
    placeholder: EmptyRange,
    reading: wrapped_reading(element, RangeOrigin, fn(content, origin) {
      deserialize_range_value(element, content, origin)
    }),
  )
}

/// A codec of a multirange of the element codec's type, as a list of
/// ranges.
pub fn multirange(element: Codec(a)) -> Codec(List(Range(a))) {
  new(
    name: "multirange of " <> name(element),
    gleam_type: "List(Range(" <> get_gleam_type(element) <> "))",
    format: format(element),
    accepts: fn(description, lookup) {
      is_compatible_multirange(description, lookup, element)
    },
    encode: fn(values, description, lookup) {
      serialize_multirange(values, description, lookup, element)
    },
    decode: fn(value, description, lookup) {
      deserialize_multirange(value, description, lookup, element)
    },
    placeholder: [],
    reading: wrapped_reading(element, multirange_origin, fn(content, origin) {
      parse_multirange(element, content, origin)
    }),
  )
}

fn deserialize_binary_multirange(
  element: Codec(a),
  bytes: BitArray,
  element_type: TypeDescription,
  lookup: TypeLookup,
) -> Result(List(Range(a)), DecodeIssue) {
  case bytes {
    <<count:size(32), rest:bits>> ->
      deserialize_binary_ranges(element, rest, count, element_type, lookup, [])
    _ -> Error(Malformed("the multirange's header is cut short"))
  }
}

fn serialize_binary_multirange(
  element: Codec(a),
  values: List(Range(a)),
  element_type: TypeDescription,
  lookup: TypeLookup,
) -> Result(Cell, String) {
  use ranges <- try(
    try_map(values, serialize_binary_range(element, _, element_type, lookup)),
  )
  let body = fold(ranges, <<>>, append_range)
  Ok(Binary(<<{ list.length(ranges) }:size(32), body:bits>>))
}

fn serialize_text_multirange(
  element: Codec(a),
  values: List(Range(a)),
  element_type: TypeDescription,
  lookup: TypeLookup,
) -> Result(Cell, String) {
  use ranges <- try(
    try_map(values, serialize_text_range(element, _, element_type, lookup)),
  )
  Ok(
    Text(<<
      "{":utf8,
      { concat(intersperse(ranges, <<",":utf8>>)) }:bits,
      "}":utf8,
    >>),
  )
}

fn multirange_origin(element: Origin) -> Origin {
  ListOrigin(element: RangeOrigin(element:))
}

fn deserialize_range_value(
  element: Codec(a),
  content: Dynamic,
  origin: Origin,
) -> Result(Range(a), ReadIssue) {
  case origin {
    RangeOrigin(element: element_origin) ->
      parse_range_value(element, coerce(content), element_origin)
    _ -> Error(NotSameType)
  }
}

fn parse_multirange(
  element: Codec(a),
  content: Dynamic,
  origin: Origin,
) -> Result(List(Range(a)), ReadIssue) {
  case origin {
    ListOrigin(element: RangeOrigin(element: element_origin)) ->
      coerce(content)
      |> try_map(parse_range_value(element, _, element_origin))
    _ -> Error(NotSameType)
  }
}

fn parse_range_value(
  element: Codec(a),
  value: Range(Dynamic),
  origin: Origin,
) -> Result(Range(a), ReadIssue) {
  case value {
    EmptyRange -> Ok(EmptyRange)
    Range(lower:, upper:) -> {
      use read_lower <- try(parse_bound_value(element, lower, origin))
      use read_upper <- try(parse_bound_value(element, upper, origin))
      Ok(Range(lower: read_lower, upper: read_upper))
    }
  }
}

fn parse_bound_value(
  element: Codec(a),
  bound: Bound(Dynamic),
  origin: Origin,
) -> Result(Bound(a), ReadIssue) {
  case bound {
    Unbounded -> Ok(Unbounded)
    Inclusive(value) -> read(element, value, origin) |> map(Inclusive)
    Exclusive(value) -> read(element, value, origin) |> map(Exclusive)
  }
}

// --- Types -------------------------------------------------------------------

fn get_range_element_type(
  description: TypeDescription,
  lookup: TypeLookup,
) -> Result(TypeDescription, String) {
  case description.kind {
    RangeKind(element_type_id:) -> find_type(element_type_id, lookup)
    Base
    | Enum(..)
    | Composite(..)
    | Domain(..)
    | Multirange(..)
    | Array(..)
    | Pseudo -> Error(description.name <> " is not a range type")
  }
}

fn get_multirange_element_type(
  description: TypeDescription,
  lookup: TypeLookup,
) -> Result(TypeDescription, String) {
  case description.kind {
    Multirange(range_type_id:) -> {
      use range_type <- try(find_type(range_type_id, lookup))
      get_range_element_type(range_type, lookup)
    }
    Base
    | Enum(..)
    | Composite(..)
    | Domain(..)
    | RangeKind(..)
    | Array(..)
    | Pseudo -> Error(description.name <> " is not a multirange type")
  }
}

fn find_type(id: Int, lookup: TypeLookup) -> Result(TypeDescription, String) {
  lookup(id)
  |> replace_error("the type " <> to_string(id) <> " is unknown")
}

// --- Binary ------------------------------------------------------------------

fn serialize_binary_range(
  element: Codec(a),
  value: Range(a),
  element_type: TypeDescription,
  lookup: TypeLookup,
) -> Result(BitArray, String) {
  case value {
    EmptyRange -> Ok(<<empty_flag>>)
    Range(lower:, upper:) -> {
      use #(lower_flags, lower_bytes) <- try(get_binary_bound(
        element,
        lower,
        element_type,
        lookup,
        lower_inclusive_flag,
        no_lower_flag,
      ))
      use #(upper_flags, upper_bytes) <- try(get_binary_bound(
        element,
        upper,
        element_type,
        lookup,
        upper_inclusive_flag,
        no_upper_flag,
      ))
      Ok(<<
        { bitwise_or(lower_flags, upper_flags) },
        lower_bytes:bits,
        upper_bytes:bits,
      >>)
    }
  }
}

fn get_binary_bound(
  element: Codec(a),
  bound: Bound(a),
  element_type: TypeDescription,
  lookup: TypeLookup,
  inclusive_flag: Int,
  infinite_flag: Int,
) -> Result(#(Int, BitArray), String) {
  case bound {
    Unbounded -> Ok(#(infinite_flag, <<>>))
    Inclusive(value) ->
      serialize_inclusive_bound(
        element,
        value,
        element_type,
        lookup,
        inclusive_flag,
      )
    Exclusive(value) ->
      serialize_exclusive_bound(element, value, element_type, lookup)
  }
}

fn serialize_bound_bytes(
  element: Codec(a),
  value: a,
  element_type: TypeDescription,
  lookup: TypeLookup,
) -> Result(BitArray, String) {
  use found <- try(encode(element, value, element_type, lookup))
  case found {
    Binary(bytes:) | Text(bytes:) ->
      Ok(<<{ byte_size(bytes) }:size(32), bytes:bits>>)
    Null -> Error("a range bound cannot be NULL")
  }
}

fn deserialize_binary_range(
  element: Codec(a),
  bytes: BitArray,
  element_type: TypeDescription,
  lookup: TypeLookup,
) -> Result(Range(a), DecodeIssue) {
  case bytes {
    <<flags, rest:bits>> ->
      deserialize_flagged_range(element, flags, rest, element_type, lookup)
    _ -> Error(Malformed("the range is empty bytes"))
  }
}

fn deserialize_flagged_range(
  element: Codec(a),
  flags: Int,
  rest: BitArray,
  element_type: TypeDescription,
  lookup: TypeLookup,
) -> Result(Range(a), DecodeIssue) {
  case bitwise_and(flags, empty_flag) != 0 {
    True -> Ok(EmptyRange)
    False -> parse_range_bounds(element, flags, rest, element_type, lookup)
  }
}

fn parse_range_bounds(
  element: Codec(a),
  flags: Int,
  rest: BitArray,
  element_type: TypeDescription,
  lookup: TypeLookup,
) -> Result(Range(a), DecodeIssue) {
  use #(lower, rest) <- try(deserialize_bound(
    element,
    rest,
    flags,
    lower_inclusive_flag,
    no_lower_flag,
    element_type,
    lookup,
  ))
  use #(upper, rest) <- try(deserialize_bound(
    element,
    rest,
    flags,
    upper_inclusive_flag,
    no_upper_flag,
    element_type,
    lookup,
  ))
  get_range_without_leftover(lower, upper, rest)
}

fn get_range_without_leftover(
  lower: Bound(a),
  upper: Bound(a),
  rest: BitArray,
) -> Result(Range(a), DecodeIssue) {
  case rest {
    <<>> -> Ok(Range(lower:, upper:))
    _ -> Error(Malformed("the range has bytes after its bounds"))
  }
}

fn get_bound_of(value: a, inclusive: Bool) -> Bound(a) {
  case inclusive {
    True -> Inclusive(value)
    False -> Exclusive(value)
  }
}

fn deserialize_bound(
  element: Codec(a),
  bytes: BitArray,
  flags: Int,
  inclusive_flag: Int,
  infinite_flag: Int,
  element_type: TypeDescription,
  lookup: TypeLookup,
) -> Result(#(Bound(a), BitArray), DecodeIssue) {
  case bitwise_and(flags, infinite_flag) != 0, bytes {
    True, _ -> Ok(#(Unbounded, bytes))
    False, <<length:size(32), value:bytes-size(length), rest:bits>> ->
      deserialize_finite_bound(
        element,
        value,
        element_type,
        lookup,
        flags,
        inclusive_flag,
        rest,
      )
    False, _ -> Error(Malformed("a range bound is cut short"))
  }
}

fn deserialize_binary_ranges(
  element: Codec(a),
  bytes: BitArray,
  remaining: Int,
  element_type: TypeDescription,
  lookup: TypeLookup,
  ranges: List(Range(a)),
) -> Result(List(Range(a)), DecodeIssue) {
  case remaining, bytes {
    0, <<>> -> Ok(reverse(ranges))
    0, _ -> Error(Malformed("the multirange has bytes after its last range"))
    _, <<length:size(32), one:bytes-size(length), rest:bits>> ->
      deserialize_next_range(
        element,
        one,
        element_type,
        lookup,
        rest,
        remaining,
        ranges,
      )
    _, _ -> Error(Malformed("the multirange's ranges are cut short"))
  }
}

// --- Text ----------------------------------------------------------------------

fn serialize_text_range(
  element: Codec(a),
  value: Range(a),
  element_type: TypeDescription,
  lookup: TypeLookup,
) -> Result(BitArray, String) {
  case value {
    EmptyRange -> Ok(<<"empty":utf8>>)
    Range(lower:, upper:) -> {
      use #(open, lower_text) <- try(get_text_bound(
        element,
        lower,
        element_type,
        lookup,
        "[",
        "(",
      ))
      use #(close, upper_text) <- try(get_text_bound(
        element,
        upper,
        element_type,
        lookup,
        "]",
        ")",
      ))
      Ok(<<
        open:utf8,
        lower_text:bits,
        ",":utf8,
        upper_text:bits,
        close:utf8,
      >>)
    }
  }
}

fn get_text_bound(
  element: Codec(a),
  bound: Bound(a),
  element_type: TypeDescription,
  lookup: TypeLookup,
  inclusive_mark: String,
  exclusive_mark: String,
) -> Result(#(String, BitArray), String) {
  case bound {
    Unbounded -> Ok(#(exclusive_mark, <<>>))
    Inclusive(value) ->
      serialize_inclusive_text(
        element,
        value,
        element_type,
        lookup,
        inclusive_mark,
      )
    Exclusive(value) ->
      serialize_exclusive_text(
        element,
        value,
        element_type,
        lookup,
        exclusive_mark,
      )
  }
}

// A bound is quoted, with each backslash and quote escaped.
fn get_quoted_bound(
  element: Codec(a),
  value: a,
  element_type: TypeDescription,
  lookup: TypeLookup,
) -> Result(BitArray, String) {
  use found <- try(encode(element, value, element_type, lookup))
  case found {
    Binary(bytes:) | Text(bytes:) ->
      Ok(<<"\"":utf8, { serialize_escaped_bytes(bytes, <<>>) }:bits, "\"":utf8>>)
    Null -> Error("a range bound cannot be NULL")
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

fn deserialize_text_range(
  element: Codec(a),
  text: String,
  element_type: TypeDescription,
  lookup: TypeLookup,
) -> Result(Range(a), DecodeIssue) {
  case lowercase(trim(text)) {
    "empty" -> Ok(EmptyRange)
    _ -> {
      use #(found, rest) <- try(parse_range(to_graphemes(trim(text))))
      get_text_range_without_leftover(
        element,
        found,
        rest,
        element_type,
        lookup,
      )
    }
  }
}

fn get_text_range_without_leftover(
  element: Codec(a),
  found: ParsedRange,
  rest: List(String),
  element_type: TypeDescription,
  lookup: TypeLookup,
) -> Result(Range(a), DecodeIssue) {
  case rest {
    [] -> get_text_range_value(element, found, element_type, lookup)
    _ -> Error(Malformed("the range text has characters after its end"))
  }
}

fn get_text_range_value(
  element: Codec(a),
  found: ParsedRange,
  element_type: TypeDescription,
  lookup: TypeLookup,
) -> Result(Range(a), DecodeIssue) {
  let ParsedRange(lower_inclusive:, lower:, upper:, upper_inclusive:) = found
  use lower <- try(get_text_bound_value(
    element,
    lower,
    lower_inclusive,
    element_type,
    lookup,
  ))
  use upper <- try(get_text_bound_value(
    element,
    upper,
    upper_inclusive,
    element_type,
    lookup,
  ))
  Ok(Range(lower:, upper:))
}

fn get_text_bound_value(
  element: Codec(a),
  text: Result(String, Nil),
  inclusive: Bool,
  element_type: TypeDescription,
  lookup: TypeLookup,
) -> Result(Bound(a), DecodeIssue) {
  case text {
    Error(Nil) -> Ok(Unbounded)
    Ok(value_text) -> {
      use value <- try(decode(
        element,
        Text(from_string(value_text)),
        element_type,
        lookup,
      ))
      Ok(get_bound_of(value, inclusive))
    }
  }
}

fn parse_range(
  characters: List(String),
) -> Result(#(ParsedRange, List(String)), DecodeIssue) {
  use #(lower_inclusive, rest) <- try(parse_opening(characters))
  use #(lower, rest) <- try(parse_bound(rest))
  use rest <- try(parse_separator(rest))
  use #(upper, rest) <- try(parse_bound(rest))
  use #(upper_inclusive, rest) <- try(parse_closing(rest))
  Ok(#(ParsedRange(lower_inclusive:, lower:, upper:, upper_inclusive:), rest))
}

// A bound: nothing (no bound), a quoted text, or an unquoted text up to the
// next comma or closing mark.
fn parse_bound(
  characters: List(String),
) -> Result(#(Result(String, Nil), List(String)), DecodeIssue) {
  case characters {
    ["\"", ..rest] -> parse_quoted_bound(rest)
    ["," as next, ..rest] | ["]" as next, ..rest] | [")" as next, ..rest] ->
      Ok(#(Error(Nil), [next, ..rest]))
    _ -> parse_plain_bound(characters)
  }
}

fn parse_quoted(
  characters: List(String),
  text: String,
) -> Result(#(String, List(String)), DecodeIssue) {
  case characters {
    ["\\", escaped, ..rest] -> parse_quoted(rest, text <> escaped)
    ["\"", "\"", ..rest] -> parse_quoted(rest, text <> "\"")
    ["\"", ..rest] -> Ok(#(text, rest))
    [character, ..rest] -> parse_quoted(rest, text <> character)
    [] -> Error(Malformed("the range text has a quote that does not close"))
  }
}

fn parse_unquoted(
  characters: List(String),
  text: String,
) -> #(String, List(String)) {
  case characters {
    [",", ..] | ["]", ..] | [")", ..] | [] -> #(text, characters)
    ["\\", escaped, ..rest] -> parse_unquoted(rest, text <> escaped)
    [character, ..rest] -> parse_unquoted(rest, text <> character)
  }
}

fn deserialize_text_multirange(
  element: Codec(a),
  text: String,
  element_type: TypeDescription,
  lookup: TypeLookup,
) -> Result(List(Range(a)), DecodeIssue) {
  case to_graphemes(trim(text)) {
    ["{", "}"] -> Ok([])
    ["{", ..rest] -> parse_ranges(element, rest, element_type, lookup, [])
    _ -> Error(Malformed("the multirange text does not start with a brace"))
  }
}

fn parse_ranges(
  element: Codec(a),
  characters: List(String),
  element_type: TypeDescription,
  lookup: TypeLookup,
  ranges: List(Range(a)),
) -> Result(List(Range(a)), DecodeIssue) {
  use #(found, rest) <- try(parse_one_range(characters))
  use value <- try(case found {
    Error(Nil) -> Ok(EmptyRange)
    Ok(parsed) -> get_text_range_value(element, parsed, element_type, lookup)
  })
  parse_range_separator(rest, element, element_type, lookup, value, ranges)
}

// One range of a multirange: Error(Nil) for `empty`.
fn parse_one_range(
  characters: List(String),
) -> Result(#(Result(ParsedRange, Nil), List(String)), DecodeIssue) {
  case characters {
    ["e", "m", "p", "t", "y", ..rest] -> Ok(#(Error(Nil), rest))
    _ -> {
      use #(parsed, rest) <- try(parse_range(characters))
      Ok(#(Ok(parsed), rest))
    }
  }
}

fn is_compatible_range(description, lookup, element) -> Bool {
  get_range_element_type(description, lookup)
  |> map(accepts(element, _, lookup))
  |> unwrap(False)
}

fn serialize_range(value, description, lookup, element) {
  use element_type <- try(get_range_element_type(description, lookup))
  case format(element) {
    BinaryFormat ->
      serialize_binary_range(element, value, element_type, lookup)
      |> map(Binary)
    TextFormat ->
      serialize_text_range(element, value, element_type, lookup)
      |> map(Text)
  }
}

fn deserialize_range(value, description, lookup, element) {
  use element_type <- try(
    get_range_element_type(description, lookup) |> map_error(Malformed),
  )
  deserialize_range_cell(value, element, element_type, lookup)
}

fn is_compatible_multirange(description, lookup, element) -> Bool {
  get_multirange_element_type(description, lookup)
  |> map(accepts(element, _, lookup))
  |> unwrap(False)
}

fn serialize_multirange(values, description, lookup, element) {
  use element_type <- try(get_multirange_element_type(description, lookup))
  case format(element) {
    BinaryFormat ->
      serialize_binary_multirange(element, values, element_type, lookup)
    TextFormat ->
      serialize_text_multirange(element, values, element_type, lookup)
  }
}

fn deserialize_multirange(value, description, lookup, element) {
  use element_type <- try(
    get_multirange_element_type(description, lookup)
    |> map_error(Malformed),
  )
  deserialize_multirange_cell(value, element, element_type, lookup)
}

fn append_range(bytes, one) {
  <<bytes:bits, { byte_size(one) }:size(32), one:bits>>
}

fn serialize_inclusive_bound(
  element: Codec(a),
  value: a,
  element_type: TypeDescription,
  lookup: fn(Int) -> Result(TypeDescription, Nil),
  inclusive_flag: Int,
) {
  use bytes <- try(serialize_bound_bytes(element, value, element_type, lookup))
  Ok(#(inclusive_flag, bytes))
}

fn serialize_exclusive_bound(
  element: Codec(a),
  value: a,
  element_type: TypeDescription,
  lookup: fn(Int) -> Result(TypeDescription, Nil),
) {
  use bytes <- try(serialize_bound_bytes(element, value, element_type, lookup))
  Ok(#(0, bytes))
}

fn deserialize_finite_bound(
  element: Codec(a),
  value: BitArray,
  element_type: TypeDescription,
  lookup: fn(Int) -> Result(TypeDescription, Nil),
  flags: Int,
  inclusive_flag: Int,
  rest: BitArray,
) {
  use found <- try(decode(element, Binary(value), element_type, lookup))
  Ok(#(get_bound_of(found, bitwise_and(flags, inclusive_flag) != 0), rest))
}

fn deserialize_next_range(
  element: Codec(a),
  one: BitArray,
  element_type: TypeDescription,
  lookup: fn(Int) -> Result(TypeDescription, Nil),
  rest: BitArray,
  remaining: Int,
  ranges: List(Range(a)),
) {
  use found <- try(deserialize_binary_range(element, one, element_type, lookup))
  deserialize_binary_ranges(element, rest, remaining - 1, element_type, lookup, [
    found,
    ..ranges
  ])
}

fn serialize_inclusive_text(
  element: Codec(a),
  value: a,
  element_type: TypeDescription,
  lookup: fn(Int) -> Result(TypeDescription, Nil),
  inclusive_mark: String,
) {
  use text <- try(get_quoted_bound(element, value, element_type, lookup))
  Ok(#(inclusive_mark, text))
}

fn serialize_exclusive_text(
  element: Codec(a),
  value: a,
  element_type: TypeDescription,
  lookup: fn(Int) -> Result(TypeDescription, Nil),
  exclusive_mark: String,
) {
  use text <- try(get_quoted_bound(element, value, element_type, lookup))
  Ok(#(exclusive_mark, text))
}

fn parse_opening(characters: List(String)) {
  case characters {
    ["[", ..rest] -> Ok(#(True, rest))
    ["(", ..rest] -> Ok(#(False, rest))
    _ -> Error(Malformed("the range text does not start with [ or ("))
  }
}

fn parse_separator(rest: List(String)) {
  case rest {
    [",", ..rest] -> Ok(rest)
    _ -> Error(Malformed("the range text has no comma between its bounds"))
  }
}

fn parse_closing(rest: List(String)) {
  case rest {
    ["]", ..rest] -> Ok(#(True, rest))
    [")", ..rest] -> Ok(#(False, rest))
    _ -> Error(Malformed("the range text does not end with ] or )"))
  }
}

fn parse_quoted_bound(rest: List(String)) {
  use #(text, rest) <- try(parse_quoted(rest, ""))
  Ok(#(Ok(text), rest))
}

fn parse_plain_bound(characters: List(String)) {
  let #(text, rest) = parse_unquoted(characters, "")
  Ok(#(Ok(text), rest))
}

fn parse_range_separator(
  rest: List(String),
  element: Codec(a),
  element_type: TypeDescription,
  lookup: fn(Int) -> Result(TypeDescription, Nil),
  value: Range(a),
  ranges: List(Range(a)),
) {
  case rest {
    [",", ..rest] ->
      parse_ranges(element, rest, element_type, lookup, [value, ..ranges])
    ["}"] -> Ok(reverse([value, ..ranges]))
    _ -> Error(Malformed("the multirange text has a character after a range"))
  }
}

fn deserialize_range_bytes(
  bytes: BitArray,
  element: Codec(a),
  element_type: TypeDescription,
  lookup: fn(Int) -> Result(TypeDescription, Nil),
) {
  use text <- try(serialize_utf8_text(bytes))
  deserialize_text_range(element, text, element_type, lookup)
}

fn deserialize_range_cell(
  value: Cell,
  element: Codec(a),
  element_type: TypeDescription,
  lookup: fn(Int) -> Result(TypeDescription, Nil),
) {
  case value {
    Null -> Error(NullValue)
    Binary(bytes:) ->
      deserialize_binary_range(element, bytes, element_type, lookup)
    Text(bytes:) ->
      deserialize_range_bytes(bytes, element, element_type, lookup)
  }
}

fn deserialize_multirange_bytes(
  bytes: BitArray,
  element: Codec(a),
  element_type: TypeDescription,
  lookup: fn(Int) -> Result(TypeDescription, Nil),
) {
  use text <- try(serialize_utf8_text(bytes))
  deserialize_text_multirange(element, text, element_type, lookup)
}

fn deserialize_multirange_cell(
  value: Cell,
  element: Codec(a),
  element_type: TypeDescription,
  lookup: fn(Int) -> Result(TypeDescription, Nil),
) {
  case value {
    Null -> Error(NullValue)
    Binary(bytes:) ->
      deserialize_binary_multirange(element, bytes, element_type, lookup)
    Text(bytes:) ->
      deserialize_multirange_bytes(bytes, element, element_type, lookup)
  }
}
