import dream_postgres/config.{
  type Config, TimeoutAfter, set_checkout_timeout, set_pool_size,
  set_query_timeout,
}

/// A pool for a service with many short queries: 20 connections, at most
/// 2 seconds for each query, and at most 500 ms of wait for a free
/// connection.
pub fn busy_service(config: Config) -> Config {
  config
  |> set_pool_size(20)
  |> set_query_timeout(TimeoutAfter(milliseconds: 2000))
  |> set_checkout_timeout(500)
}
