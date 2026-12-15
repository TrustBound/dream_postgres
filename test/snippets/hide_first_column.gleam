import dream_postgres/interceptor.{
  type Answer, type Outcome, type Request, CopyFromAnswer, CopyToAnswer,
  SqlAnswer, StatementAnswer,
}
import dream_postgres/raw.{type Cell, CommandResult, Null}
import gleam/list
import gleam/result

/// Gives NULL in place of the first column of each row that the database
/// sends.
pub fn hide_first_column(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  next(request)
  |> result.map(with_first_column_hidden)
}

fn with_first_column_hidden(answer: Answer) -> Answer {
  case answer {
    StatementAnswer(description:, types:, result: command_result) ->
      StatementAnswer(
        description:,
        types:,
        result: CommandResult(
          ..command_result,
          rows: list.map(command_result.rows, hide_first_cell),
        ),
      )
    SqlAnswer(..) | CopyFromAnswer(..) | CopyToAnswer(..) -> answer
  }
}

fn hide_first_cell(row: List(Cell)) -> List(Cell) {
  case row {
    [_first, ..rest] -> [Null, ..rest]
    [] -> []
  }
}
