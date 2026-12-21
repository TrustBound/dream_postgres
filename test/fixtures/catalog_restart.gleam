//// End a supervised pool between preparing the statement and using
//// its description. The old checkout cannot use the new pool's catalog.

import dream_errors.{get_cause}
import dream_postgres/codec.{int}
import dream_postgres/config.{set_pool_size}
import dream_postgres/error.{type Reason}
import dream_postgres/pool.{
  create_named_connection, create_pool_child, create_pool_name,
  run_with_connection,
}
import dream_postgres/query.{affected, one, query}
import dream_postgres/row.{single}
import driver/servers.{first_driver_server}
import driver/test_tracer.{
  install_test_tracer, on_next_span_end, record_spans_here,
}
import fixtures/server_pools.{config}
import fixtures/supervisors.{restart_named_pool, stop_supervisor}
import gleam/erlang/process.{new_subject, receive, send}
import gleam/otp/static_supervisor.{OneForOne, add, new, start}
import gleam/result.{flatten, map_error, replace_error, try}
import gleam/string.{inspect}

/// Check both the in-flight failure and the restarted child's first query.
pub fn restart_catalog() -> Result(#(Reason, Int), String) {
  restart_catalog_on(first_driver_server.port)
}

/// Observe loss of the old catalog and a successful query on this server.
pub fn restart_catalog_on(port) {
  let name = create_pool_name("catalog_restart")
  use child <- try(
    config(port)
    |> set_pool_size(1)
    |> create_pool_child(name:)
    |> map_error(inspect),
  )
  use started <- try(
    new(OneForOne) |> add(child) |> start |> map_error(inspect),
  )
  let outcome = check_replacement(started.pid, create_named_connection(name))
  stop_supervisor(started.pid)
  outcome
}

fn check_replacement(supervisor, pool) {
  use reason <- try(
    run_with_connection(pool, run: interrupt(supervisor, _))
    |> map_error(inspect)
    |> flatten,
  )
  use answer <- try(
    one(query("SELECT 42"), single(int), pool) |> map_error(inspect),
  )
  Ok(#(reason, answer))
}

fn interrupt(supervisor, held) {
  install_test_tracer()
  record_spans_here()
  let restarted = new_subject()
  on_next_span_end(fn() { send(restarted, restart_named_pool(supervisor)) })
  let answer = affected(query("SELECT 17"), held)
  use Nil <- try(
    receive(restarted, 5000)
    |> replace_error("No statement span ended")
    |> flatten,
  )
  case answer {
    Error(failure) -> Ok(get_cause(failure).reason)
    Ok(_) -> Error("The original checkout unexpectedly finished its query")
  }
}
