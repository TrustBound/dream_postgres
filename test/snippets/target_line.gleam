import dream_postgres/config.{type Config, get_connection_settings}
import gleam/int.{to_string}

/// The host and the port of a config, for a log line. The settings never
/// hold the password.
pub fn format_target(config: Config) -> String {
  let settings = get_connection_settings(config)
  settings.host <> ":" <> to_string(settings.port)
}
