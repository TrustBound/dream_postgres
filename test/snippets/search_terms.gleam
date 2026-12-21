import dream_postgres/text_search.{
  Lexeme, Term, WeightA, ts_query_to_string, ts_vector_to_string,
}

/// Format a search term with an explicit weight.
pub fn format_search_terms() -> #(String, String) {
  #(
    ts_vector_to_string([Lexeme("river", [#(1, WeightA)])]),
    ts_query_to_string(Term("river", [WeightA], False)),
  )
}
