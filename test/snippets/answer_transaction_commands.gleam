import dream_postgres/interceptor.{type Outcome, type Request, Sql, SqlAnswer}
import dream_postgres/raw.{CommandResult}

/// Answers the `BEGIN` and the `COMMIT` of a transaction, so a test of the
/// transaction needs no database.
pub fn answer_transaction_commands(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  case request.kind, request.sql {
    Sql, "BEGIN" ->
      Ok(SqlAnswer([CommandResult(rows: [], tag: "BEGIN", count: 0)]))
    Sql, "COMMIT" ->
      Ok(SqlAnswer([CommandResult(rows: [], tag: "COMMIT", count: 0)]))
    _, _ -> next(request)
  }
}
