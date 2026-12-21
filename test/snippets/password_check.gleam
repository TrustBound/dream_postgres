import dream_errors.{type Error}
import dream_postgres/codec.{bool, text}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection}
import dream_postgres/query.{add_secret_parameter, named, one, parameter, query}
import dream_postgres/row.{single}

/// Checks a password against its stored SHA-256 hash in hex. The password
/// is a secret parameter, so a recording of this query never holds it.
pub fn password_matches(
  password: String,
  stored_hash: String,
  connection: Connection,
) -> Result(Bool, Error(PostgresError)) {
  "SELECT encode(sha256(convert_to($1, 'UTF8')), 'hex') = $2"
  |> query
  |> named("password.matches")
  |> add_secret_parameter(text, password)
  |> parameter(text, stored_hash)
  |> one(single(bool), connection)
}
