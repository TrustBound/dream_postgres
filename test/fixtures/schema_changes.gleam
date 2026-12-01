//// The steps of the `check_schema` tests. Each makes the table
//// `public.<name> (id int4, email text NOT NULL, nickname text)`, takes
//// its hash, may change the table, checks the hash, and drops the table.
//// Each test has a table name of its own, so the tests can run at once.

import dream_errors.{type Error}
import dream_postgres/boot_check.{
  SchemaFingerprint, check_schema, schema_fingerprint,
}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection}
import dream_postgres/query.{run_sql}
import gleam/result

/// Takes the hash of `public.<name>`, then checks it with no change
/// between.
pub fn check_unchanged(
  connection: Connection,
  name: String,
) -> Result(Nil, List(Error(PostgresError))) {
  with_table(connection, name, "", fn(table) {
    schema_fingerprint(connection, [table], []) |> result.map_error(listed)
  })
}

/// Takes the hash of `public.<name>`, drops the NOT NULL of `email`, then
/// checks the hash.
pub fn check_after_dropping_not_null(
  connection: Connection,
  name: String,
) -> Result(Nil, List(Error(PostgresError))) {
  with_table(
    connection,
    name,
    "ALTER TABLE public." <> name <> " ALTER COLUMN email DROP NOT NULL",
    fn(table) {
      schema_fingerprint(connection, [table], []) |> result.map_error(listed)
    },
  )
}

// Makes the table, takes its hash with `hash`, runs `change`, checks the
// hash with `check_schema`, and drops the table.
fn with_table(
  connection: Connection,
  name: String,
  change: String,
  hash: fn(String) -> Result(String, List(Error(PostgresError))),
) -> Result(Nil, List(Error(PostgresError))) {
  let table = "public." <> name
  let _ = run_sql("DROP TABLE IF EXISTS " <> table, connection)
  use Nil <- result.try(
    run_sql(
      "CREATE TABLE "
        <> table
        <> " (id int4, email text NOT NULL, nickname text)",
      connection,
    )
    |> result.map_error(listed),
  )
  let checked = {
    use expected <- result.try(hash(table))
    use Nil <- result.try(run_change(connection, change))
    check_schema(connection, [
      SchemaFingerprint(
        module: "app/models/user",
        tables: [table],
        types: [],
        hash: expected,
      ),
    ])
  }
  let _ = run_sql("DROP TABLE " <> table, connection)
  checked
}

fn run_change(
  connection: Connection,
  change: String,
) -> Result(Nil, List(Error(PostgresError))) {
  case change {
    "" -> Ok(Nil)
    _ -> run_sql(change, connection) |> result.map_error(listed)
  }
}

fn listed(failure: Error(PostgresError)) -> List(Error(PostgresError)) {
  [failure]
}
