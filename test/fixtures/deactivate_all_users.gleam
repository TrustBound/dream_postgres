//// The query `user.deactivate_all`, for the tests of answers with no
//// database.

import dream_errors.{type Error}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection}
import dream_postgres/query.{affected, named, query}

/// Deactivates every user, and gives the number of users changed.
///
/// ## Example
///
/// ```gleam
/// deactivate_all_users.run(connection)
/// ```
pub fn run(connection: Connection) -> Result(Int, Error(PostgresError)) {
  query("UPDATE users SET active = false")
  |> named("user.deactivate_all")
  |> affected(connection)
}
