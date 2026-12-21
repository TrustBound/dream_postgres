import dream_postgres/codec.{type Field, field, int, text}
import dream_postgres/interceptor.{
  type Outcome, type Request, column, deserialize_parameter, rows,
}
import gleam/option.{Some}

/// Answers `user.find` for the user 7 without the database. Every other
/// request goes on to the database.
pub fn answer_user_seven(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  case request.name, request.parameters {
    Some("user.find"), [id] -> answer_user(id, request, next)
    _, _ -> next(request)
  }
}

fn answer_user(
  id: Field,
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  case deserialize_parameter(id, int) {
    Ok(7) -> rows([column("email", "text")], [[field(text, "ada@example.com")]])
    _ -> next(request)
  }
}
