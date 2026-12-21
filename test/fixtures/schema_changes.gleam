//// The steps of the `check_schema` tests. Each makes the table
//// `public.<name> (id int4, email text NOT NULL, nickname text)`, takes
//// its hash, may change the table, checks the hash, and drops the table.
//// Each test has a table name of its own, so the tests can run at once.

import dream_errors.{type Error}
import dream_postgres/boot_check.{
  SchemaFingerprint, load_schema_fingerprint, validate_schema,
}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection}
import dream_postgres/query.{run_sql}
import gleam/result.{map_error, try}

/// Takes the hash of `public.<name>`, then checks it with no change
/// between.
pub fn check_unchanged(
  name: String,
  connection: Connection,
) -> Result(Nil, List(Error(PostgresError))) {
  with_table(name, "", connection, run: fn(table) {
    load_schema_fingerprint([table], [], connection) |> map_error(listed)
  })
}

/// Takes the hash of `public.<name>`, drops the NOT NULL of `email`, then
/// checks the hash.
pub fn check_after_dropping_not_null(
  name: String,
  connection: Connection,
) -> Result(Nil, List(Error(PostgresError))) {
  with_table(
    name,
    "ALTER TABLE public." <> name <> " ALTER COLUMN email DROP NOT NULL",
    connection,
    run: fn(table) {
      load_schema_fingerprint([table], [], connection) |> map_error(listed)
    },
  )
}

// Makes the table, takes its hash with `hash`, runs `change`, checks the
// hash with `check_schema`, and drops the table.
fn with_table(
  name: String,
  change: String,
  connection: Connection,
  run hash: fn(String) -> Result(String, List(Error(PostgresError))),
) -> Result(Nil, List(Error(PostgresError))) {
  let table = "public." <> name
  let _ = run_sql("DROP TABLE IF EXISTS " <> table, connection)
  use Nil <- try(
    run_sql(
      "CREATE TABLE "
        <> table
        <> " (id int4, email text NOT NULL, nickname text)",
      connection,
    )
    |> map_error(listed),
  )
  let checked = {
    use expected <- try(hash(table))
    use Nil <- try(run_change(change, connection))
    validate_schema(
      [
        SchemaFingerprint(
          module: "app/models/user",
          tables: [table],
          types: [],
          hash: expected,
        ),
      ],
      connection,
    )
  }
  let _ = run_sql("DROP TABLE " <> table, connection)
  checked
}

fn run_change(
  change: String,
  connection: Connection,
) -> Result(Nil, List(Error(PostgresError))) {
  case change {
    "" -> Ok(Nil)
    _ -> run_sql(change, connection) |> map_error(listed)
  }
}

fn listed(failure: Error(PostgresError)) -> List(Error(PostgresError)) {
  [failure]
}
