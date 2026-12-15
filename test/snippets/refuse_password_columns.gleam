import dream_postgres/interceptor.{
  type Answer, type Outcome, type Request, CopyFromAnswer, CopyToAnswer,
  SqlAnswer, StatementAnswer, refuse,
}
import dream_postgres/raw.{type ColumnDescription, type StatementDescription}
import gleam/list
import gleam/result

/// Refuses each answer that has a column named `password`, so no password
/// hash reaches the code that reads the rows.
pub fn refuse_password_columns(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  next(request)
  |> result.try(check_columns)
}

fn check_columns(answer: Answer) -> Outcome {
  case answer {
    StatementAnswer(description:, ..) | CopyToAnswer(description:, ..) ->
      refuse_a_password_column(answer, description)
    SqlAnswer(..) | CopyFromAnswer(..) -> Ok(answer)
  }
}

fn refuse_a_password_column(
  answer: Answer,
  description: StatementDescription(String),
) -> Outcome {
  case list.any(description.columns, is_password) {
    True -> Error(refuse("the answer has a password column"))
    False -> Ok(answer)
  }
}

fn is_password(column: ColumnDescription(String)) -> Bool {
  column.name == "password"
}
