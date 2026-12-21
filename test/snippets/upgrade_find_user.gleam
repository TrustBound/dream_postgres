import dream_errors.{type Error}
import dream_postgres/codec.{int, text}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection}
import dream_postgres/query.{named, one, parameter, query}
import dream_postgres/row.{type Row, column, row}

pub type FindUserRow {
  FindUserRow(id: Int, name: String, email: String)
}

pub fn find_user(
  id: Int,
  connection: Connection,
) -> Result(FindUserRow, Error(PostgresError)) {
  "SELECT id, name, email FROM users WHERE id = $1"
  |> query
  |> named("user.find")
  |> parameter(int, id)
  |> one(find_user_row(), connection)
}

fn find_user_row() -> Row(FindUserRow) {
  use id <- column(int)
  use name <- column(text)
  use email <- column(text)
  row(FindUserRow(id:, name:, email:))
}
