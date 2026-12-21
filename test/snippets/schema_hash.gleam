import dream_errors.{type Error}
import dream_postgres/boot_check.{load_schema_fingerprint}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection}

/// Compute the schema hash for a model backed by one table.
pub fn load_table_hash(
  table: String,
  connection: Connection,
) -> Result(String, Error(PostgresError)) {
  load_schema_fingerprint([table], [], connection)
}
