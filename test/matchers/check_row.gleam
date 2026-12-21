//// A matcher that checks the row reader of the chain against the columns
//// of a result.

import dream_postgres/error.{type Reason}
import dream_postgres/row.{type Row}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}
import fixtures/codec_rows.{check_columns}
import fixtures/described_column.{type DescribedColumn}

/// Check the public reader against an empty result and retain any type error.
pub fn check_row(
  result: MatchResult(Row(a)),
  columns: List(DescribedColumn),
) -> MatchResult(Result(List(a), Reason)) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(reader) -> MatchOk(check_columns(reader, columns))
  }
}
