//// The Gleam values of PostgreSQL's full text search types: `tsvector`
//// and `tsquery`.

import gleam/int.{to_string}
import gleam/list.{contains, filter, map}
import gleam/string.{concat, join, replace}

/// The weight of a lexeme's position. `D` is the default.
pub type Weight {
  /// Marks a position with the highest default ranking weight.
  WeightA
  /// Marks a position with the second highest default ranking weight.
  WeightB
  /// Marks a position with the third highest default ranking weight.
  WeightC
  /// Uses the default weight of an unmarked position.
  WeightD
}

/// A lexeme of a `tsvector`, with its positions (1 to 16383) and their
/// weights.
pub type Lexeme {
  /// Pairs a normalized search term with its weighted occurrences.
  Lexeme(word: String, positions: List(#(Int, Weight)))
}

/// A `tsvector`: its lexemes, in PostgreSQL's order.
pub type TsVector =
  List(Lexeme)

/// A `tsquery`.
pub type TsQuery {
  /// The query of no terms, which PostgreSQL makes from a text with no
  /// lexemes.
  EmptyQuery
  /// A word, with the weights it must have (none for any weight), and
  /// whether it matches as a prefix (`word:*`).
  Term(word: String, weights: List(Weight), prefix: Bool)
  /// Matches documents that do not satisfy the operand.
  Not(TsQuery)
  /// Matches documents that satisfy both operands.
  And(TsQuery, TsQuery)
  /// Matches documents that satisfy either operand.
  Or(TsQuery, TsQuery)
  /// `left <distance> right`: `right` follows `left` at `distance`.
  Phrase(distance: Int, left: TsQuery, right: TsQuery)
}

/// The text of a `tsvector`, as PostgreSQL writes it: each lexeme quoted,
/// then its positions, as in `'a':1A 'cat' 'fat':2,3`. A position of
/// weight `D` has no letter.
///
/// ### Format a search term with an explicit weight <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/search_terms.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/text_search.{
///   Lexeme, Term, WeightA, ts_query_to_string, ts_vector_to_string,
/// }
///
/// /// Format a search term with an explicit weight.
/// pub fn format_search_terms() -> #(String, String) {
///   #(
///     ts_vector_to_string([Lexeme("river", [#(1, WeightA)])]),
///     ts_query_to_string(Term("river", [WeightA], False)),
///   )
/// }
/// ```
pub fn ts_vector_to_string(vector: TsVector) -> String {
  vector
  |> map(format_lexeme_text)
  |> join(" ")
}

/// The text of a `tsquery`, as PostgreSQL writes it:
/// `'fat' & ( 'rat' | 'cat' )`. An operand is in parentheses when its
/// operator binds less tightly than the one around it, and the right
/// operand of `<->` is in parentheses when it is a `<->` too. The query of
/// no terms is the empty text.
///
/// ### Format a search term with an explicit weight <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/search_terms.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/text_search.{
///   Lexeme, Term, WeightA, ts_query_to_string, ts_vector_to_string,
/// }
///
/// /// Format a search term with an explicit weight.
/// pub fn format_search_terms() -> #(String, String) {
///   #(
///     ts_vector_to_string([Lexeme("river", [#(1, WeightA)])]),
///     ts_query_to_string(Term("river", [WeightA], False)),
///   )
/// }
/// ```
pub fn ts_query_to_string(query: TsQuery) -> String {
  format_query_text(query, outside_priority, False)
}

fn format_lexeme_text(lexeme: Lexeme) -> String {
  serialize_word(lexeme.word) <> format_positions_text(lexeme.positions)
}

fn format_positions_text(positions: List(#(Int, Weight))) -> String {
  case positions {
    [] -> ""
    _ -> ":" <> join(map(positions, format_position_text), ",")
  }
}

fn format_position_text(position: #(Int, Weight)) -> String {
  let #(place, weight) = position
  to_string(place) <> get_position_weight_letter(weight)
}

fn get_position_weight_letter(weight: Weight) -> String {
  case weight {
    WeightD -> ""
    _ -> get_weight_letter(weight)
  }
}

fn get_weight_letter(weight: Weight) -> String {
  case weight {
    WeightA -> "A"
    WeightB -> "B"
    WeightC -> "C"
    WeightD -> "D"
  }
}

// A word in single quotes, with each quote and backslash doubled.
fn serialize_word(word: String) -> String {
  let escaped =
    word
    |> replace("\\", "\\\\")
    |> replace("'", "''")
  "'" <> escaped <> "'"
}

// How tightly each operator binds, as PostgreSQL ranks them.
const outside_priority = 0

const or_priority = 1

const and_priority = 2

const phrase_priority = 3

const not_priority = 4

// The text of a query inside an operator of `parent_priority`.
// `right_of_phrase` says whether the query is the right operand of a
// phrase operator.
fn format_query_text(
  query: TsQuery,
  parent_priority: Int,
  right_of_phrase: Bool,
) -> String {
  case query {
    EmptyQuery -> ""
    Term(word:, weights:, prefix:) ->
      serialize_word(word) <> get_term_marks(weights, prefix)
    Not(operand) -> "!" <> format_query_text(operand, not_priority, False)
    And(left, right) ->
      format_operator_text(
        left,
        " & ",
        right,
        and_priority,
        parent_priority,
        False,
      )
    Or(left, right) ->
      format_operator_text(
        left,
        " | ",
        right,
        or_priority,
        parent_priority,
        False,
      )
    Phrase(distance:, left:, right:) ->
      format_operator_text(
        left,
        get_phrase_operator(distance),
        right,
        phrase_priority,
        parent_priority,
        right_of_phrase,
      )
  }
}

fn format_operator_text(
  left: TsQuery,
  operator: String,
  right: TsQuery,
  priority: Int,
  parent_priority: Int,
  phrase_right_of_phrase: Bool,
) -> String {
  let text =
    format_query_text(left, priority, False)
    <> operator
    <> format_query_text(right, priority, priority == phrase_priority)
  case
    has_operator_parentheses(priority, parent_priority, phrase_right_of_phrase)
  {
    True -> "( " <> text <> " )"
    False -> text
  }
}

fn get_phrase_operator(distance: Int) -> String {
  case distance {
    1 -> " <-> "
    _ -> " <" <> to_string(distance) <> "> "
  }
}

// The marks after a term's word: `*` for a prefix, then its weights in the
// order A, B, C, D.
fn get_term_marks(weights: List(Weight), prefix: Bool) -> String {
  let letters =
    [WeightA, WeightB, WeightC, WeightD]
    |> filter(contains(weights, _))
    |> map(get_weight_letter)
    |> concat
  case get_prefix_mark(prefix) <> letters {
    "" -> ""
    marks -> ":" <> marks
  }
}

fn get_prefix_mark(prefix: Bool) -> String {
  case prefix {
    True -> "*"
    False -> ""
  }
}

fn has_operator_parentheses(
  priority: Int,
  parent_priority: Int,
  phrase_right_of_phrase: Bool,
) -> Bool {
  priority < parent_priority || phrase_right_of_phrase
}
