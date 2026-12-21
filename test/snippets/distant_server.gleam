import dream_postgres/config.{
  type Config, host, set_cancel_timeout, set_connect_timeout,
  set_health_check_interval, set_return_rollback_timeout, set_setup_timeout,
}

/// A pool on a server in another region: more time to connect and to log
/// in, less time for a cancel, and fewer health checks. Each time is in
/// milliseconds.
pub fn distant_server(config: Config) -> Config {
  config
  |> host("db.eu-west.example.com")
  |> set_connect_timeout(3000)
  |> set_setup_timeout(15_000)
  |> set_cancel_timeout(1000)
  |> set_health_check_interval(60_000)
  |> set_return_rollback_timeout(5000)
}
