import dream_errors.{type Error}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection}
import dream_postgres/transaction.{
  commit, create_rollback_failure, step, transaction,
}
import gleam/function.{identity}
import snippets/create_user.{create_user}

/// A wrong transaction: its step drops the error of a failed statement.
/// PostgreSQL then answers COMMIT with ROLLBACK, and `commit` gives the
/// error of the failed statement.
pub fn create_user_and_drop_error(
  email: String,
  name: String,
  connection: Connection,
) -> Result(Nil, Error(PostgresError)) {
  transaction(
    connection,
    database: identity,
    rollback_also_failed: create_rollback_failure,
  )
  |> step(insert_and_drop_error(email, name, _))
  |> commit
}

fn insert_and_drop_error(
  email: String,
  name: String,
  connection: Connection,
) -> Result(Nil, Error(PostgresError)) {
  let _dropped_error = create_user(email, name, connection)
  Ok(Nil)
}
