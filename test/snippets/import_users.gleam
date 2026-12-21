import dream_errors.{type Error}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection}
import dream_postgres/transaction.{
  commit, create_rollback_failure, run_transaction, step, transaction,
}
import gleam/function.{identity}
import gleam/list.{count, map}
import gleam/result.{is_ok}
import snippets/create_user.{create_user}
import snippets/user_row.{type User}

/// Stores each person as a user in one transaction, and gives the number
/// of users stored. A person whose email has a user already fails only
/// its own savepoint, and the others are stored.
pub fn import_users(
  people: List(#(String, String)),
  connection: Connection,
) -> Result(Int, Error(PostgresError)) {
  transaction(
    connection,
    database: identity,
    rollback_also_failed: create_rollback_failure,
  )
  |> run_transaction(import_each(people, _))
}

fn import_each(
  people: List(#(String, String)),
  transaction_connection: Connection,
) -> Result(Int, Error(PostgresError)) {
  people
  |> map(import_one(_, transaction_connection))
  |> count(is_ok)
  |> Ok
}

/// A transaction on the connection of a transaction runs as a savepoint.
fn import_one(
  person: #(String, String),
  transaction_connection: Connection,
) -> Result(User, Error(PostgresError)) {
  let #(email, name) = person
  transaction(
    transaction_connection,
    database: identity,
    rollback_also_failed: create_rollback_failure,
  )
  |> step(create_user(email, name, _))
  |> commit
}
