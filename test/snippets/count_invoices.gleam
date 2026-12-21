import dream_errors.{type Error}
import dream_postgres/codec.{int}
import dream_postgres/copy.{run_copy_to}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection}
import dream_postgres/query.{one, query}
import dream_postgres/row.{single}
import dream_postgres/transaction.{
  create_rollback_failure, run_transaction, transaction,
}
import gleam/function.{identity}
import gleam/list.{length, prepend}

/// The number of invoices, in one transaction. The COPY reads each total
/// with a codec that takes no NULL, so a NULL total stops it. The
/// transaction stays usable, and a query counts the invoices instead.
pub fn count_invoices(
  connection: Connection,
) -> Result(Int, Error(PostgresError)) {
  transaction(
    connection,
    database: identity,
    rollback_also_failed: create_rollback_failure,
  )
  |> run_transaction(count_invoices_in_transaction)
}

fn count_invoices_in_transaction(
  connection: Connection,
) -> Result(Int, Error(PostgresError)) {
  let totals =
    run_copy_to(
      query("SELECT total FROM billing.invoices"),
      connection,
      read: single(int),
      from: [],
      with: prepend,
    )
  case totals {
    Ok(all_totals) -> Ok(length(all_totals))
    Error(_null_total) ->
      query("SELECT count(*) FROM billing.invoices")
      |> one(single(int), connection)
  }
}
