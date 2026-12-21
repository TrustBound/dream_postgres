//// Observe Bind messages at the server boundary.

import dream_postgres/codec.{int}
import dream_postgres/config.{set_pool_size}
import dream_postgres/pool.{start_pool, stop_pool}
import dream_postgres/query.{type Query, one, query}
import dream_postgres/row.{type Row, single}
import driver/proxy.{read_bind, start_proxy, stop_proxy, watch_bind}
import driver/servers.{first_driver_server}
import fixtures/server_pools
import gleam/result.{map_error, try}
import gleam/string.{inspect}

/// Warm the session, then return a row and the Bind payload of its query.
pub fn read_parameters(
  subject: Query,
  reader: Row(a),
) -> Result(#(a, BitArray), String) {
  use #(port, proxy) <- try(start_proxy(first_driver_server.port))
  let response = run_query(port, proxy, subject, reader)
  stop_proxy(proxy)
  response
}

fn run_query(port, proxy, subject, reader) {
  use pool <- try(
    server_pools.config(port)
    |> set_pool_size(1)
    |> start_pool
    |> map_error(inspect),
  )
  let result = capture_parameters(proxy, subject, reader, pool)
  stop_pool(pool)
  result
}

fn capture_parameters(proxy, subject, reader, pool) {
  use _started <- try(
    one(query("SELECT 1"), single(int), pool) |> map_error(inspect),
  )
  let watch = watch_bind(proxy)
  use value <- try(one(subject, reader, pool) |> map_error(inspect))
  use bytes <- try(read_bind(watch))
  Ok(#(value, bytes))
}
