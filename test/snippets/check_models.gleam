import dream_errors.{type Error}
import dream_postgres/boot_check.{SchemaFingerprint, validate_schema}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection}

/// The schema of the user module when it was generated.
pub const user_schema =
  SchemaFingerprint(
    module: "app/models/user",
    tables: ["public.users"],
    types: [],
    hash: "41437081a0c965016a4ec7e8d4f16e650be16bea5d22317d552c0e782c7e6988",
  )

/// Stops the app at boot when the schema of a model changed after the
/// model was generated.
pub fn check_models(
  connection: Connection,
) -> Result(Nil, List(Error(PostgresError))) {
  validate_schema([user_schema], connection)
}
