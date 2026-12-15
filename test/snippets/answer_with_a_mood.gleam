import dream_postgres/interceptor.{type Outcome, type Request, StatementAnswer}
import dream_postgres/raw.{
  Base, Binary, ColumnDescription, CommandResult, Enum, ParameterDescription,
  StatementDescription, TypeDescription,
}
import gleam/option.{None, Some}

/// Answers `user.mood`, a query with one `text` parameter and a column of
/// the enum `mood`. `interceptor.rows` makes columns of base types only,
/// so this answer is built from its parts.
pub fn answer_with_a_mood(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  case request.name {
    Some("user.mood") ->
      Ok(StatementAnswer(
        description: StatementDescription(
          parameters: [ParameterDescription(type_id: 25)],
          columns: [
            ColumnDescription(
              name: "mood",
              type_id: 16_400,
              type_modifier: -1,
              table_id: 0,
              column_number: 0,
            ),
          ],
        ),
        types: [
          TypeDescription(
            id: 25,
            schema: "pg_catalog",
            name: "text",
            kind: Base,
          ),
          TypeDescription(
            id: 16_400,
            schema: "public",
            name: "mood",
            kind: Enum(labels: ["happy", "sad"]),
          ),
        ],
        result: CommandResult(
          rows: [[Binary(<<"sad":utf8>>)]],
          tag: "SELECT 1",
          count: 1,
        ),
      ))
    Some(_) | None -> next(request)
  }
}
