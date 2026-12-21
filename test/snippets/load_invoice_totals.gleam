import dream_errors.{type Error}
import dream_postgres/codec.{type Field, field, int}
import dream_postgres/copy.{run_copy_from}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection}
import dream_postgres/table.{create_table_in_schema}

/// Stores one invoice row for each total, in the table `invoices` of the
/// schema `billing`.
pub fn load_invoice_totals(
  totals: List(Int),
  connection: Connection,
) -> Result(Int, Error(PostgresError)) {
  run_copy_from(
    connection,
    into: create_table_in_schema("billing", "invoices"),
    columns: ["total"],
    rows: totals,
    write: total_fields,
  )
}

fn total_fields(total: Int) -> List(Field) {
  [field(int, total)]
}
