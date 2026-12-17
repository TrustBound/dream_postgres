import dream_errors.{type Error}
import dream_postgres/config.{get_connection_settings}
import dream_postgres/error.{type PostgresError}
import dream_postgres/url.{parse_database_url}
import gleam/int
import gleam/result

/// The database that a URL points to, without its password, such as
/// `ada@db.example.com:5432/app`, to log before the pool starts.
pub fn database_target(
  database_url: String,
) -> Result(String, Error(PostgresError)) {
  use config <- result.try(parse_database_url(database_url))
  let settings = get_connection_settings(config)
  Ok(
    settings.user
    <> "@"
    <> settings.host
    <> ":"
    <> int.to_string(settings.port)
    <> "/"
    <> settings.database,
  )
}
