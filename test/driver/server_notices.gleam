//// A single public session keeps a notice and the SQL that triggered it
//// on the same backend. Always release the pool, even on failure.

import dream_postgres/codec.{int}
import dream_postgres/config.{type ServerNotice, notices, set_pool_size}
import dream_postgres/pool.{start_pool, stop_pool}
import dream_postgres/query.{one, query}
import dream_postgres/row.{single}
import dream_postgres/sql_state.{sql_state_to_string}
import driver/fake_server.{Answer, start_fake_server}
import driver/servers.{first_driver_server}
import driver/test_tracer.{
  type RecordedSpan, install_test_tracer, record_spans_here, spans_now,
}
import fixtures/server_pools.{config}
import gleam/erlang/process.{type Subject, new_subject, receive}
import gleam/list.{filter_map, key_find}
import gleam/result.{map_error, replace_error, try}
import gleam/string.{inspect}

/// Receive a warning from the public subscriber during login or idle time.
pub fn read_initial_notice(reply) {
  use #(port, _peer) <- try(start_fake_server(Answer(reply)))
  with_notices(port, wait_for_login)
}

/// Read the SQLSTATE from the notice delivered for this operation.
pub fn read_statement_notice(run) {
  with_notices(first_driver_server.port, run)
}

/// With no subscriber, check the next query's result and every status
/// code delivered to the caller's tracer.
pub fn read_next_status(run) {
  use pool <- try(
    config(first_driver_server.port)
    |> set_pool_size(1)
    |> start_pool
    |> map_error(inspect),
  )
  let result = observe_next(pool, run)
  stop_pool(pool)
  result
}

/// Check a successful query on the same member after returning it to the pool.
pub fn read_after_return(pool) {
  install_test_tracer()
  record_spans_here()
  use value <- try(
    one(query("SELECT 1"), single(int), pool) |> map_error(inspect),
  )
  Ok(#(value, filter_map(spans_now(), read_status)))
}

fn with_notices(port, run) {
  let subscriber = new_subject()
  use pool <- try(
    config(port)
    |> set_pool_size(1)
    |> notices(subscriber)
    |> start_pool
    |> map_error(inspect),
  )
  let result = read_notice(pool, subscriber, run)
  stop_pool(pool)
  result
}

fn wait_for_login(_pool) {
  Ok(Nil)
}

fn read_notice(pool, subscriber: Subject(ServerNotice(String)), run) {
  use Nil <- try(run(pool))
  use notice <- try(
    receive(subscriber, 5000) |> replace_error("No notice within five seconds"),
  )
  Ok(sql_state_to_string(notice.sql_state))
}

fn observe_next(pool, run) {
  use Nil <- try(run(pool))
  read_after_return(pool)
}

fn read_status(span: RecordedSpan) {
  key_find(span.attributes, "db.response.status_code")
}
