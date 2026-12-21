//// A transaction as a plan of steps: its options, its steps, and the run
//// that commits it or rolls it back.
////
//// ### A read-only transaction with one snapshot <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/user_report.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
////
//// ```gleam
//// import dream_errors.{type Error}
//// import dream_postgres/codec.{int}
//// import dream_postgres/error.{type PostgresError}
//// import dream_postgres/pool.{type Connection}
//// import dream_postgres/query.{one, query}
//// import dream_postgres/row.{single}
//// import dream_postgres/transaction.{
////   RepeatableRead, commit, create_rollback_failure, isolation, set_read_only,
////   step, transaction,
//// }
//// import gleam/function.{identity}
////
//// /// The number of users, read in a transaction that sees one snapshot and
//// /// writes nothing.
//// pub fn user_report(
////   connection: Connection,
//// ) -> Result(Int, Error(PostgresError)) {
////   transaction(
////     connection,
////     database: identity,
////     rollback_also_failed: create_rollback_failure,
////   )
////   |> isolation(RepeatableRead)
////   |> set_read_only
////   |> step(count_users)
////   |> commit
//// }
////
//// fn count_users(connection: Connection) -> Result(Int, Error(PostgresError)) {
////   query("SELECT count(*) FROM users")
////   |> one(single(int), connection)
//// }
//// ```

import dream_errors.{type Error, Unavailable, map_cause}
import dream_postgres/error.{
  type PostgresError, type ServerError, CommitRolledBack,
  OptionsInNestedTransaction, PostgresError, RollbackAlsoFailed,
  UnexpectedCommitAnswer,
}
import dream_postgres/internal/error/failure.{failure}
import dream_postgres/internal/pool/connection_state.{
  type HeldConnection, HeldInsideTransaction, HeldOutsideTransaction, NotHeld,
  create_transaction_connection, get_failed_statement, hold, placement,
  run_held_sql, run_held_sql_with_postgres_error,
}
import dream_postgres/pool.{
  type Connection, connection_to_hidden, hidden_to_connection,
}
import dream_postgres/raw.{type CommandResult}
import gleam/int.{to_string}
import gleam/list
import gleam/option.{type Option, None, Some, values}
import gleam/result.{flatten, map_error, replace, try}
import gleam/string.{join}

/// The isolation level of a transaction, as PostgreSQL names it.
pub type Isolation {
  /// Each statement sees the rows that were committed before it started.
  /// This is the default of PostgreSQL.
  ReadCommitted
  /// Each statement sees the rows that were committed before the first
  /// statement of the transaction started.
  RepeatableRead
  /// Like `RepeatableRead`, and the commit fails with a serialization
  /// failure when the transactions could not have run one after the other.
  Serializable
}

/// A transaction plan with no step yet. Only such a plan can go to `run_transaction`.
pub type NoSteps

/// A transaction plan with one step or more. Such a plan goes to `commit`.
pub type HasSteps

/// A transaction plan: its connection, its options and its steps. Nothing
/// is sent before `commit` or `run_transaction`. `value` is the result of the last
/// step, `cause` is the cause of the plan's `dream_errors.Error`, and
/// `steps` is `NoSteps` or `HasSteps`.
pub opaque type Transaction(value, cause, steps) {
  Transaction(
    connection: Connection,
    database: fn(PostgresError) -> cause,
    rollback_also_failed: fn(Error(cause), PostgresError) -> cause,
    isolation: Option(Isolation),
    read_only: Bool,
    body: fn(Connection) -> Result(value, Error(cause)),
  )
}

/// Joins the error of a failed step and the error of the `ROLLBACK` after
/// it into one `PostgresError`, for a transaction where every error is a
/// database error. The reason `RollbackAlsoFailed` keeps both errors
/// whole, and `error.sql_state` gives the SQLSTATE of the step.
///
/// ### A read-only transaction with one snapshot <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/user_report.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/codec.{int}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
/// import dream_postgres/query.{one, query}
/// import dream_postgres/row.{single}
/// import dream_postgres/transaction.{
///   RepeatableRead, commit, create_rollback_failure, isolation, set_read_only,
///   step, transaction,
/// }
/// import gleam/function.{identity}
///
/// /// The number of users, read in a transaction that sees one snapshot and
/// /// writes nothing.
/// pub fn user_report(
///   connection: Connection,
/// ) -> Result(Int, Error(PostgresError)) {
///   transaction(
///     connection,
///     database: identity,
///     rollback_also_failed: create_rollback_failure,
///   )
///   |> isolation(RepeatableRead)
///   |> set_read_only
///   |> step(count_users)
///   |> commit
/// }
///
/// fn count_users(connection: Connection) -> Result(Int, Error(PostgresError)) {
///   query("SELECT count(*) FROM users")
///   |> one(single(int), connection)
/// }
/// ```
pub fn create_rollback_failure(
  step_error: Error(PostgresError),
  rollback_error: PostgresError,
) -> PostgresError {
  PostgresError(
    query_name: None,
    sql: None,
    reason: RollbackAlsoFailed(step_error:, rollback_error:),
  )
}

/// A transaction plan on the connection, with no step yet. It sends
/// nothing. The error of the plan is `dream_errors.Error(cause)`.
///
/// - `database` makes the cause of a database error: a database error
///   keeps its kind (`Retry`, `Conflict`, `Unavailable` and so on), and
///   `database` changes only its cause. `function.identity` keeps the
///   `PostgresError`.
/// - `rollback_also_failed` makes the cause for a failed step whose
///   `ROLLBACK` also failed. It gets the error of the step and the error
///   of the rollback, and the plan gives `Unavailable` with that cause.
///   `transaction.create_rollback_failure` joins the two into one `PostgresError`.
///
/// On the connection of a transaction, the plan runs as a savepoint: its
/// failure undoes only its own work.
///
/// ### A read-only transaction with one snapshot <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/user_report.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/codec.{int}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
/// import dream_postgres/query.{one, query}
/// import dream_postgres/row.{single}
/// import dream_postgres/transaction.{
///   RepeatableRead, commit, create_rollback_failure, isolation, set_read_only,
///   step, transaction,
/// }
/// import gleam/function.{identity}
///
/// /// The number of users, read in a transaction that sees one snapshot and
/// /// writes nothing.
/// pub fn user_report(
///   connection: Connection,
/// ) -> Result(Int, Error(PostgresError)) {
///   transaction(
///     connection,
///     database: identity,
///     rollback_also_failed: create_rollback_failure,
///   )
///   |> isolation(RepeatableRead)
///   |> set_read_only
///   |> step(count_users)
///   |> commit
/// }
///
/// fn count_users(connection: Connection) -> Result(Int, Error(PostgresError)) {
///   query("SELECT count(*) FROM users")
///   |> one(single(int), connection)
/// }
/// ```
pub fn transaction(
  connection: Connection,
  database database: fn(PostgresError) -> cause,
  rollback_also_failed rollback_also_failed: fn(Error(cause), PostgresError) ->
    cause,
) -> Transaction(Nil, cause, NoSteps) {
  Transaction(
    connection:,
    database:,
    rollback_also_failed:,
    isolation: None,
    read_only: False,
    body: fn(_transaction_connection) { Ok(Nil) },
  )
}

/// Adds a database step: a function of the connection of the
/// transaction. The cause of its error goes through `database`, and its
/// value goes to the next `check` or `add_dependent_step`.
///
/// ### A read-only transaction with one snapshot <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/user_report.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/codec.{int}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
/// import dream_postgres/query.{one, query}
/// import dream_postgres/row.{single}
/// import dream_postgres/transaction.{
///   RepeatableRead, commit, create_rollback_failure, isolation, set_read_only,
///   step, transaction,
/// }
/// import gleam/function.{identity}
///
/// /// The number of users, read in a transaction that sees one snapshot and
/// /// writes nothing.
/// pub fn user_report(
///   connection: Connection,
/// ) -> Result(Int, Error(PostgresError)) {
///   transaction(
///     connection,
///     database: identity,
///     rollback_also_failed: create_rollback_failure,
///   )
///   |> isolation(RepeatableRead)
///   |> set_read_only
///   |> step(count_users)
///   |> commit
/// }
///
/// fn count_users(connection: Connection) -> Result(Int, Error(PostgresError)) {
///   query("SELECT count(*) FROM users")
///   |> one(single(int), connection)
/// }
/// ```
pub fn step(
  plan: Transaction(before, cause, steps),
  database_step: fn(Connection) -> Result(value, Error(PostgresError)),
) -> Transaction(value, cause, HasSteps) {
  let Transaction(
    connection:,
    database:,
    rollback_also_failed:,
    isolation:,
    read_only:,
    body:,
  ) = plan
  Transaction(
    connection:,
    database:,
    rollback_also_failed:,
    isolation:,
    read_only:,
    body: run_step(_, body, database_step, database),
  )
}

/// Adds a database step that takes the value of the step before it.
///
/// ### Store a user and an account <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/sign_up.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/codec.{int}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
/// import dream_postgres/query.{one, parameter, query}
/// import dream_postgres/row.{single}
/// import dream_postgres/transaction.{
///   add_dependent_step, commit, create_rollback_failure, step, transaction,
/// }
/// import gleam/function.{identity}
/// import snippets/create_user.{create_user}
/// import snippets/user_row.{type User}
///
/// /// Stores a new user and an account for the user in one transaction, and
/// /// gives the id of the account.
/// pub fn sign_up(
///   email: String,
///   name: String,
///   connection: Connection,
/// ) -> Result(Int, Error(PostgresError)) {
///   transaction(
///     connection,
///     database: identity,
///     rollback_also_failed: create_rollback_failure,
///   )
///   |> step(create_user(email, name, _))
///   |> add_dependent_step(open_account)
///   |> commit
/// }
///
/// /// Opens an account for the user that the step before stored.
/// fn open_account(
///   user: User,
///   connection: Connection,
/// ) -> Result(Int, Error(PostgresError)) {
///   "INSERT INTO accounts (user_id) VALUES ($1) RETURNING id"
///   |> query
///   |> parameter(int, user.id)
///   |> one(single(int), connection)
/// }
/// ```
pub fn add_dependent_step(
  plan: Transaction(before, cause, HasSteps),
  database_step: fn(before, Connection) -> Result(value, Error(PostgresError)),
) -> Transaction(value, cause, HasSteps) {
  let Transaction(
    connection:,
    database:,
    rollback_also_failed:,
    isolation:,
    read_only:,
    body:,
  ) = plan
  Transaction(
    connection:,
    database:,
    rollback_also_failed:,
    isolation:,
    read_only:,
    body: run_dependent_step(_, body, database_step, database),
  )
}

/// Adds a rule on the value of the step before it, with the plan's own
/// error type. An error rolls the transaction back.
///
/// ### Move money between accounts <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/move_money.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error, Invalid}
/// import dream_postgres/codec.{int}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
/// import dream_postgres/query.{affected, one, parameter, query}
/// import dream_postgres/row.{single}
/// import dream_postgres/transaction.{check, commit, step, transaction}
/// import gleam/result.{replace}
///
/// /// Why a move of money failed.
/// pub type MoveMoneyCause {
///   /// The first account has less money than the move takes.
///   NotEnoughFunds(balance: Int, wanted: Int)
///   /// A statement of the move failed.
///   Database(PostgresError)
///   /// A step failed, and the rollback after it failed too.
///   RollbackAlsoFailed(
///     step_error: Error(MoveMoneyCause),
///     rollback_error: PostgresError,
///   )
/// }
///
/// /// Moves money from one account to another in one transaction. Nothing
/// /// changes when the first account has too little money.
/// pub fn move_money(
///   from: Int,
///   to: Int,
///   cents: Int,
///   connection: Connection,
/// ) -> Result(Nil, Error(MoveMoneyCause)) {
///   transaction(
///     connection,
///     database: Database,
///     rollback_also_failed: RollbackAlsoFailed,
///   )
///   |> step(debit(from, cents, _))
///   |> check(require_funds(_, cents))
///   |> step(credit(to, cents, _))
///   |> commit
/// }
///
/// /// Takes the cents from the account, and gives the new balance.
/// fn debit(
///   account_id: Int,
///   cents: Int,
///   connection: Connection,
/// ) -> Result(Int, Error(PostgresError)) {
///   "UPDATE accounts SET balance = balance - $1 WHERE id = $2 RETURNING balance"
///   |> query
///   |> parameter(int, cents)
///   |> parameter(int, account_id)
///   |> one(single(int), connection)
/// }
///
/// /// Refuses a balance below 0 after the debit.
/// fn require_funds(
///   balance_after: Int,
///   wanted: Int,
/// ) -> Result(Nil, Error(MoveMoneyCause)) {
///   case balance_after >= 0 {
///     True -> Ok(Nil)
///     False ->
///       Error(Invalid(
///         "not enough funds",
///         NotEnoughFunds(balance: balance_after + wanted, wanted:),
///       ))
///   }
/// }
///
/// /// Adds the cents to the account.
/// fn credit(
///   account_id: Int,
///   cents: Int,
///   connection: Connection,
/// ) -> Result(Nil, Error(PostgresError)) {
///   "UPDATE accounts SET balance = balance + $1 WHERE id = $2"
///   |> query
///   |> parameter(int, cents)
///   |> parameter(int, account_id)
///   |> affected(connection)
///   |> replace(Nil)
/// }
/// ```
pub fn check(
  plan: Transaction(before, cause, HasSteps),
  rule: fn(before) -> Result(value, Error(cause)),
) -> Transaction(value, cause, HasSteps) {
  let Transaction(
    connection:,
    database:,
    rollback_also_failed:,
    isolation:,
    read_only:,
    body:,
  ) = plan
  Transaction(
    connection:,
    database:,
    rollback_also_failed:,
    isolation:,
    read_only:,
    body: validate_step(_, body, rule),
  )
}

/// Sets the isolation level of the transaction. A transaction inside a
/// transaction cannot set it, and gives `OptionsInNestedTransaction`.
///
/// ### A read-only transaction with one snapshot <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/user_report.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/codec.{int}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
/// import dream_postgres/query.{one, query}
/// import dream_postgres/row.{single}
/// import dream_postgres/transaction.{
///   RepeatableRead, commit, create_rollback_failure, isolation, set_read_only,
///   step, transaction,
/// }
/// import gleam/function.{identity}
///
/// /// The number of users, read in a transaction that sees one snapshot and
/// /// writes nothing.
/// pub fn user_report(
///   connection: Connection,
/// ) -> Result(Int, Error(PostgresError)) {
///   transaction(
///     connection,
///     database: identity,
///     rollback_also_failed: create_rollback_failure,
///   )
///   |> isolation(RepeatableRead)
///   |> set_read_only
///   |> step(count_users)
///   |> commit
/// }
///
/// fn count_users(connection: Connection) -> Result(Int, Error(PostgresError)) {
///   query("SELECT count(*) FROM users")
///   |> one(single(int), connection)
/// }
/// ```
pub fn isolation(
  plan: Transaction(value, cause, steps),
  isolation: Isolation,
) -> Transaction(value, cause, steps) {
  Transaction(..plan, isolation: Some(isolation))
}

/// Makes the transaction read only: a write in it fails. A transaction
/// inside a transaction cannot set it, and gives
/// `OptionsInNestedTransaction`.
///
/// ### A read-only transaction with one snapshot <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/user_report.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/codec.{int}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
/// import dream_postgres/query.{one, query}
/// import dream_postgres/row.{single}
/// import dream_postgres/transaction.{
///   RepeatableRead, commit, create_rollback_failure, isolation, set_read_only,
///   step, transaction,
/// }
/// import gleam/function.{identity}
///
/// /// The number of users, read in a transaction that sees one snapshot and
/// /// writes nothing.
/// pub fn user_report(
///   connection: Connection,
/// ) -> Result(Int, Error(PostgresError)) {
///   transaction(
///     connection,
///     database: identity,
///     rollback_also_failed: create_rollback_failure,
///   )
///   |> isolation(RepeatableRead)
///   |> set_read_only
///   |> step(count_users)
///   |> commit
/// }
///
/// fn count_users(connection: Connection) -> Result(Int, Error(PostgresError)) {
///   query("SELECT count(*) FROM users")
///   |> one(single(int), connection)
/// }
/// ```
pub fn set_read_only(
  plan: Transaction(value, cause, steps),
) -> Transaction(value, cause, steps) {
  Transaction(..plan, read_only: True)
}

/// Runs the plan: `BEGIN`, each step in order up to the first error, then
/// `COMMIT`, or `ROLLBACK` after an error. A commit that the server
/// answered with a rollback is `CommitRolledBack`, with the error that
/// failed the transaction. When the `ROLLBACK` after an error also fails,
/// the result is `Unavailable` with the cause that `rollback_also_failed`
/// made from both errors.
///
/// ### A read-only transaction with one snapshot <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/user_report.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/codec.{int}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
/// import dream_postgres/query.{one, query}
/// import dream_postgres/row.{single}
/// import dream_postgres/transaction.{
///   RepeatableRead, commit, create_rollback_failure, isolation, set_read_only,
///   step, transaction,
/// }
/// import gleam/function.{identity}
///
/// /// The number of users, read in a transaction that sees one snapshot and
/// /// writes nothing.
/// pub fn user_report(
///   connection: Connection,
/// ) -> Result(Int, Error(PostgresError)) {
///   transaction(
///     connection,
///     database: identity,
///     rollback_also_failed: create_rollback_failure,
///   )
///   |> isolation(RepeatableRead)
///   |> set_read_only
///   |> step(count_users)
///   |> commit
/// }
///
/// fn count_users(connection: Connection) -> Result(Int, Error(PostgresError)) {
///   query("SELECT count(*) FROM users")
///   |> one(single(int), connection)
/// }
/// ```
pub fn commit(
  plan: Transaction(value, cause, steps),
) -> Result(value, Error(cause)) {
  execute(plan, plan.body)
}

/// Runs the plan with one callback that does all the work with the
/// connection of the transaction. `Ok` commits, and `Error` rolls back. A
/// plan with steps cannot go to `run_transaction`.
///
/// ### Go on in the transaction after a stopped COPY <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/count_invoices.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/codec.{int}
/// import dream_postgres/copy.{run_copy_to}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
/// import dream_postgres/query.{one, query}
/// import dream_postgres/row.{single}
/// import dream_postgres/transaction.{
///   create_rollback_failure, run_transaction, transaction,
/// }
/// import gleam/function.{identity}
/// import gleam/list.{length, prepend}
///
/// /// The number of invoices, in one transaction. The COPY reads each total
/// /// with a codec that takes no NULL, so a NULL total stops it. The
/// /// transaction stays usable, and a query counts the invoices instead.
/// pub fn count_invoices(
///   connection: Connection,
/// ) -> Result(Int, Error(PostgresError)) {
///   transaction(
///     connection,
///     database: identity,
///     rollback_also_failed: create_rollback_failure,
///   )
///   |> run_transaction(count_invoices_in_transaction)
/// }
///
/// fn count_invoices_in_transaction(
///   connection: Connection,
/// ) -> Result(Int, Error(PostgresError)) {
///   let totals =
///     run_copy_to(
///       query("SELECT total FROM billing.invoices"),
///       connection,
///       read: single(int),
///       from: [],
///       with: prepend,
///     )
///   case totals {
///     Ok(all_totals) -> Ok(length(all_totals))
///     Error(_null_total) ->
///       query("SELECT count(*) FROM billing.invoices")
///       |> one(single(int), connection)
///   }
/// }
/// ```
pub fn run_transaction(
  plan: Transaction(Nil, cause, NoSteps),
  callback: fn(Connection) -> Result(value, Error(cause)),
) -> Result(value, Error(cause)) {
  execute(plan, callback)
}

/// What the command tags of the answer to `COMMIT` mean: `COMMIT` is a
/// commit, and `ROLLBACK` is a rollback, with the report of the
/// statement that failed the transaction.
@internal
pub fn handle_commit_answer(
  tags: List(String),
  aborted_by: Option(ServerError),
) -> Result(Nil, Error(PostgresError)) {
  case tags {
    ["COMMIT"] -> Ok(Nil)
    ["ROLLBACK"] -> Error(rolled_back(aborted_by, "COMMIT"))
    _ -> Error(failure(None, Some("COMMIT"), UnexpectedCommitAnswer(tags:)))
  }
}

/// The SQL of an isolation level, for `BEGIN`.
fn serialize_isolation(isolation: Isolation) -> String {
  case isolation {
    ReadCommitted -> "ISOLATION LEVEL READ COMMITTED"
    RepeatableRead -> "ISOLATION LEVEL REPEATABLE READ"
    Serializable -> "ISOLATION LEVEL SERIALIZABLE"
  }
}

fn execute(
  plan: Transaction(planned, cause, steps),
  body: fn(Connection) -> Result(value, Error(cause)),
) -> Result(value, Error(cause)) {
  case placement(connection_to_hidden(plan.connection)) {
    NotHeld ->
      hold(connection_to_hidden(plan.connection), run: run_outermost(
        _,
        plan,
        body,
      ))
      |> map_error(create_plan_failure(_, plan))
      |> flatten
    HeldOutsideTransaction(held:) -> run_outermost(held, plan, body)
    HeldInsideTransaction(held:, savepoints:) ->
      run_nested(held, savepoints, plan, body)
  }
}

// A database error as an error of the plan: the same kind, with the cause
// that `database` makes.
fn plan_error(
  plan: Transaction(planned, cause, steps),
  database_error: Error(PostgresError),
) -> Error(cause) {
  map_cause(database_error, plan.database)
}

fn run_outermost(
  held: HeldConnection,
  plan: Transaction(planned, cause, steps),
  body: fn(Connection) -> Result(value, Error(cause)),
) -> Result(value, Error(cause)) {
  use _begun <- try(
    run_held_sql(held, create_begin_sql(plan)) |> map_error(plan_error(plan, _)),
  )
  case body(hidden_to_connection(create_transaction_connection(held, 0))) {
    Ok(value) ->
      run_commit(held)
      |> replace(value)
      |> map_error(plan_error(plan, _))
    Error(step_error) -> undo(held, plan, "ROLLBACK", step_error)
  }
}

fn create_begin_sql(plan: Transaction(planned, cause, steps)) -> String {
  let modes =
    [
      option.map(plan.isolation, serialize_isolation),
      case plan.read_only {
        True -> Some("READ ONLY")
        False -> None
      },
    ]
    |> values
  format_begin(modes)
}

// Sends COMMIT. The report of a failed statement clears when the
// transaction ends, so it is read before the COMMIT.
fn run_commit(held: HeldConnection) -> Result(Nil, Error(PostgresError)) {
  use get_abort_reason <- try(get_abort_reason(held, "COMMIT"))
  use results <- try(run_held_sql(held, "COMMIT"))
  results
  |> list.map(get_command_tag)
  |> handle_commit_answer(get_abort_reason)
}

// The server error that failed the open transaction: from the state of
// the connection, or from the replay.
fn get_abort_reason(
  held: HeldConnection,
  sql: String,
) -> Result(Option(ServerError), Error(PostgresError)) {
  get_failed_statement(held)
  |> map_error(failure(None, Some(sql), _))
}

fn rolled_back(
  aborted_by: Option(ServerError),
  sql: String,
) -> Error(PostgresError) {
  failure(None, Some(sql), CommitRolledBack(cause: aborted_by))
}

// Rolls back after the error of a step, and gives that error. When the
// rollback fails too, it gives `Unavailable` with the cause that
// `rollback_also_failed` makes from both errors, so neither is lost.
fn undo(
  held: HeldConnection,
  plan: Transaction(planned, cause, steps),
  rollback_sql: String,
  step_error: Error(cause),
) -> Result(value, Error(cause)) {
  case run_held_sql_with_postgres_error(held, rollback_sql) {
    Ok(_rolled_back) -> Error(step_error)
    Error(rollback_error) ->
      Error(Unavailable(
        "the rollback after a failed step failed",
        plan.rollback_also_failed(step_error, rollback_error),
      ))
  }
}

fn run_nested(
  held: HeldConnection,
  savepoints: Int,
  plan: Transaction(planned, cause, steps),
  body: fn(Connection) -> Result(value, Error(cause)),
) -> Result(value, Error(cause)) {
  use _no_options <- try(case plan.isolation, plan.read_only {
    None, False -> Ok(Nil)
    Some(_), _ | None, True ->
      Error(plan_error(plan, failure(None, None, OptionsInNestedTransaction)))
  })
  let name = create_savepoint_name(savepoints + 1)
  use _saved <- try(
    run_held_sql(held, "SAVEPOINT " <> name)
    |> map_error(plan_error(plan, _)),
  )
  run_savepoint_body(body, held, savepoints, plan, name)
}

// The name of the savepoint at a depth. It never comes from the app.
fn create_savepoint_name(depth: Int) -> String {
  "dream_postgres_savepoint_" <> to_string(depth)
}

fn rollback_to_sql(name: String) -> String {
  "ROLLBACK TO SAVEPOINT " <> name <> "; RELEASE SAVEPOINT " <> name
}

// Releases the savepoint of a nested transaction that succeeded. When a
// statement in it failed, the savepoint is rolled back instead, so the
// outer transaction can go on, and the result is `CommitRolledBack`.
fn run_release_savepoint(
  held: HeldConnection,
  plan: Transaction(planned, cause, steps),
  name: String,
) -> Result(Nil, Error(cause)) {
  let release_sql = "RELEASE SAVEPOINT " <> name
  use get_abort_reason <- try(
    get_abort_reason(held, release_sql) |> map_error(plan_error(plan, _)),
  )
  case get_abort_reason {
    None ->
      run_held_sql(held, release_sql)
      |> replace(Nil)
      |> map_error(plan_error(plan, _))
    Some(_report) ->
      undo(
        held,
        plan,
        rollback_to_sql(name),
        plan_error(plan, rolled_back(get_abort_reason, release_sql)),
      )
  }
}

fn run_step(transaction_connection, body, database_step, database) {
  use _before <- try(body(transaction_connection))
  database_step(transaction_connection)
  |> map_error(map_cause(_, database))
}

fn run_dependent_step(transaction_connection, body, database_step, database) {
  use before <- try(body(transaction_connection))
  database_step(before, transaction_connection)
  |> map_error(map_cause(_, database))
}

fn validate_step(transaction_connection, body, rule) {
  try(body(transaction_connection), rule)
}

fn create_plan_failure(reason, plan) {
  plan_error(plan, failure(None, None, reason))
}

fn get_command_tag(command_result: CommandResult) {
  command_result.tag
}

fn format_begin(modes: List(String)) {
  case modes {
    [] -> "BEGIN"
    _ -> "BEGIN " <> join(modes, ", ")
  }
}

fn run_savepoint_body(
  body: fn(Connection) -> Result(value, Error(cause)),
  held: HeldConnection,
  savepoints: Int,
  plan: Transaction(planned, cause, steps),
  name: String,
) {
  case
    body(
      hidden_to_connection(create_transaction_connection(held, savepoints + 1)),
    )
  {
    Ok(value) ->
      run_release_savepoint(held, plan, name)
      |> replace(value)
    Error(step_error) -> undo(held, plan, rollback_to_sql(name), step_error)
  }
}
