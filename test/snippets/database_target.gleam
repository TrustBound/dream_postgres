import dream_errors.{type Error}
import dream_postgres/config.{get_connection_settings}
import dream_postgres/error.{type PostgresError}
import dream_postgres/url.{parse_database_url}
import gleam/int.{to_string}
import gleam/result.{try}

/// The database that a URL points to, without its password, such as
/// `ada@db.example.com:5432/app`, to log before the pool starts.
pub fn database_target(
  database_url: String,
) -> Result(String, Error(PostgresError)) {
  use config <- try(parse_database_url(database_url))
  let settings = get_connection_settings(config)
  Ok(
    settings.user
    <> "@"
    <> settings.host
    <> ":"
    <> to_string(settings.port)
    <> "/"
    <> settings.database,
  )
}
