import dream_errors.{type Error}
import dream_postgres/codec.{int}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection}
import dream_postgres/query.{one, parameter, query}
import dream_postgres/row.{single}
import dream_postgres/transaction.{
  add_dependent_step, commit, create_rollback_failure, step, transaction,
}
import gleam/function.{identity}
import snippets/create_user.{create_user}
import snippets/user_row.{type User}

/// Stores a new user and an account for the user in one transaction, and
/// gives the id of the account.
pub fn sign_up(
  email: String,
  name: String,
  connection: Connection,
) -> Result(Int, Error(PostgresError)) {
  transaction(
    connection,
    database: identity,
    rollback_also_failed: create_rollback_failure,
  )
  |> step(create_user(email, name, _))
  |> add_dependent_step(open_account)
  |> commit
}

/// Opens an account for the user that the step before stored.
fn open_account(
  user: User,
  connection: Connection,
) -> Result(Int, Error(PostgresError)) {
  "INSERT INTO accounts (user_id) VALUES ($1) RETURNING id"
  |> query
  |> parameter(int, user.id)
  |> one(single(int), connection)
}
