import dream_postgres/interceptor.{
  type Outcome, type Request, type RowFeed, CopyFrom, CopyFromAnswer, CopyTo,
  Sql, Statement, get_next_copy_row,
}
import gleam/option.{None, Some}

/// Stores nothing: answers each `copy_from` with the number of its rows.
pub fn count_copied_rows(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  case request.kind {
    CopyFrom(rows:, ..) -> Ok(CopyFromAnswer(count: count_rows(rows, 0)))
    Statement | Sql | CopyTo -> next(request)
  }
}

fn count_rows(rows: RowFeed, counted: Int) -> Int {
  case get_next_copy_row(rows) {
    Some(#(_fields, rest)) -> count_rows(rest, counted + 1)
    None -> counted
  }
}
