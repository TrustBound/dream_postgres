import dream_postgres/codec.{field, int, nullable, text}
import dream_postgres/interceptor.{
  type Outcome, type Request, CopyFrom, CopyTo, Sql, Statement, column,
  copy_to_rows,
}
import gleam/option.{None, Some}

pub fn answer_user_export(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  case request.kind {
    CopyTo ->
      copy_to_rows([column("id", "int4"), column("email", "text")], [
        [field(int, 1), field(nullable(text), Some("ada@example.com"))],
        [field(int, 2), field(nullable(text), None)],
      ])
    Statement | Sql | CopyFrom(..) -> next(request)
  }
}
