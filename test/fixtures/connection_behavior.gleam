//// Public application behavior on a single checked out session.
//// The peers and controls below are confined to disposable databases.

import dream_errors.{type Error, get_cause}
import dream_postgres/codec.{int, text}
import dream_postgres/config.{
  type ServerNotice, CacheStatements, NoStatementCache, NoTimeout, TimeoutAfter,
  notices, set_cancel_timeout, set_pool_size, set_query_timeout,
  set_setup_timeout, set_statement_cache, tls,
}
import dream_postgres/error.{type PostgresError, Server, SqlStatementFailed}
import dream_postgres/pool.{run_with_connection, start_pool, stop_pool}
import dream_postgres/query.{all, one, parameter, query, run_sql}
import dream_postgres/row.{single}
import dream_postgres/server_text.{describe, start_connection, stop_connection}
import dream_postgres/sql_state.{sql_state_to_string}
import driver/cancel_gate.{
  gate_events, record_gate, release_gate, start_cancel_gate, stop_cancel_gate,
}
import driver/proxy.{
  client_end, close_client, start_proxy, stop_proxy, watch_client_end,
}
import driver/server_connection.{
  caller_answer, start_announced_caller, start_in_ended_owner,
}
import driver/servers.{first_driver_server}
import fixtures/driver_tls.{verify_full}
import fixtures/listen_messages.{receive_messages}
import fixtures/live_query.{read_tags, run_session}
import fixtures/pool_faults.{run_observed_session}
import fixtures/query_frames.{observe_sql}
import fixtures/server_pools.{config}
import gleam/bit_array.{from_string, to_string}
import gleam/erlang/process.{type Pid, new_subject}
import gleam/list.{map}
import gleam/option.{Some}
import gleam/result.{flatten, map_error, try}
import gleam/string.{contains, inspect}

const options = "-c debug_print_rewritten=on -c client_min_messages=log"

const classes = "SELECT relname FROM pg_class WHERE relname = 'pg_class'"

const noisy =
  "CREATE FUNCTION pg_temp.noisy(n int) RETURNS int LANGUAGE plpgsql AS $$ BEGIN RAISE NOTICE 'row %', n; RETURN n; END $$"

const noisy_query = "SELECT pg_temp.noisy(g) FROM generate_series(1, 3) AS g"

const prepared =
  "SELECT name || ' ' || (generic_plans + custom_plans)::text FROM pg_prepared_statements ORDER BY name"

/// Read the rewrite notice and relation metadata on the same Parse.
pub fn read_tree(port) {
  use session <- try(
    start_connection(config(port), options:) |> map_error(inspect),
  )
  let reply = describe(session, from_string(classes))
  stop_connection(session)
  use result <- try(reply |> map_error(inspect))
  use found <- try(check_notice(result.notices))
  Ok(#(found, result.description.columns))
}

/// Return each value and the interleaved notices from the server.
pub fn read_interleaved(port) {
  let messages = new_subject()
  use held <- with_settings(config(port) |> notices(messages), _)
  use Nil <- try(run_sql(noisy, held) |> map_error(inspect))
  use rows <- try(
    all(query(noisy_query), single(int), held) |> map_error(inspect),
  )
  use reports <- try(receive_messages(messages, count: 3, within: 2000))
  Ok(#(map(reports, fn(report) { report.message }), rows))
}

/// Check the server's version setting instead of a driver's private cache.
pub fn read_version(port) {
  use held <- run_session(port, _)
  one(
    query("SELECT current_setting('server_version_num')::int / 10000"),
    single(int),
    held,
  )
  |> map_error(inspect)
}

/// Confirm the backend, the transaction's SQLSTATE, and its end tag.
pub fn read_abort(port, ending) {
  use held <- run_session(port, _)
  use before <- try(backend(held))
  use Nil <- try(run_sql("BEGIN", held) |> map_error(inspect))
  use code <- try(read_code(one(query("SELECT 1/0"), single(int), held)))
  use failed <- try(read_code(run_sql("SELECT 42", held)))
  use tags <- try(read_tags(ending, held))
  use after <- try(backend(held))
  Ok(#(before == after, code, failed, tags))
}

/// A batch failure includes the number of successful statements.
pub fn read_batch(port, sql) {
  use held <- run_session(port, _)
  use failure <- try(read_fault(run_sql(sql, held)))
  use next <- try(simple(held))
  Ok(#(failure, next))
}

/// A lost session reports the loss to the checkout that owned it.
pub fn read_closed(port, cached) {
  use #(local, proxy) <- try(start_proxy(port))
  let settings = config(local) |> set_statement_cache(cache(cached))
  let result = with_settings(settings, close_and_run(proxy, _))
  stop_proxy(proxy)
  result
}

/// Run both requests on one backend. The second must stay behind
/// the pending cancel socket even though the server finished the first.
pub fn read_gated(port) {
  use #(local, gate) <- try(start_cancel_gate(port))
  let settings =
    config(local)
    |> set_cancel_timeout(5000)
    |> set_query_timeout(TimeoutAfter(200))
  let result = with_settings(settings, observe_gate(gate, _))
  stop_cancel_gate(gate)
  result
}

/// Verify a real cancellation, then the same session and a later request.
pub fn read_cancel(port) {
  let settings =
    config(port)
    |> set_query_timeout(TimeoutAfter(300))
    |> set_cancel_timeout(200)
  use held <- with_settings(settings, _)
  use before <- try(backend(held))
  use fault <- try(read_fault(run_sql("SELECT pg_sleep(30)", held)))
  use Nil <- try(run_sql("SELECT pg_sleep(0.24)", held) |> map_error(inspect))
  use after <- try(backend(held))
  Ok(#(fault, before == after))
}

/// Check an actual integer parameter and binary result on a TLS connection.
pub fn read_secure(port) {
  use held <-
    with_settings(
      config(port) |> tls(verify_full()) |> set_query_timeout(NoTimeout),
      _,
    )
  one(query("SELECT $1::int4") |> parameter(int, 42), single(int), held)
  |> map_error(inspect)
}

/// SHOW and pg_prepared_statements are public server observations.
pub fn read_cache(port, cached) {
  let settings = config(port) |> set_statement_cache(cache(cached))
  use held <- with_settings(settings, _)
  use _first <- try(
    one(query("SELECT 42"), single(int), held) |> map_error(inspect),
  )
  use _second <- try(
    one(query("SELECT 42"), single(int), held) |> map_error(inspect),
  )
  use results <- try(observe_sql(prepared, held))
  case results {
    [result] -> Ok(result.rows)
    other -> Error(inspect(other))
  }
}

/// Invalid input fails before a cache miss could send a Parse.
pub fn read_invalid(port, cached) {
  let settings = config(port) |> set_statement_cache(cache(cached))
  use held <- with_settings(settings, _)
  use statement <- try(
    read_fault(one(query("SELECT 1\u{0000}"), single(int), held)),
  )
  use simple <- try(read_fault(run_sql("SELECT 1\u{0000}", held)))
  use next <- try(read_echo(held))
  Ok(#(statement, simple, next))
}

/// A malformed request to describe a statement fails independently.
pub fn read_invalid_description(port) {
  use session <- try(
    start_connection(config(port), options: "") |> map_error(inspect),
  )
  let result = describe(session, <<"SELECT 1", 0>>)
  stop_connection(session)
  read_fault(result)
}

/// Wait for the Terminate frame on an explicit close or when the owner exits.
pub fn read_end(owner_exits) {
  use #(local, proxy) <- try(start_proxy(first_driver_server.port))
  let watch = watch_client_end(proxy)
  let outcome = finish_connection(local, owner_exits)
  let bytes = client_end(watch)
  stop_proxy(proxy)
  use Nil <- try(outcome)
  Ok(bytes)
}

/// The public checkout must ignore unrelated mailbox traffic.
pub fn read_stray() {
  use held, session <- run_observed_session(config(first_driver_server.port), _)
  let _sent = send_unrelated(session, <<"not a socket message">>)
  read_echo(held)
}

/// A suspended process cannot answer the application before its deadline.
pub fn read_suspended() {
  let settings =
    config(first_driver_server.port)
    |> set_setup_timeout(1200)
    |> set_cancel_timeout(200)
    |> set_query_timeout(TimeoutAfter(300))
  use held, session <- run_observed_session(settings, _)
  let _paused = suspend_session(session)
  read_fault(run_sql("SELECT 1", held))
}

fn check_notice(notices: List(ServerNotice(BitArray))) {
  case notices {
    [report] -> check_detail(report.message, report.detail)
    _ -> Error("Expected exactly one rewrite notice")
  }
}

fn check_detail(message, detail) {
  case detail {
    Some(bytes) -> {
      use tree <- try(to_string(bytes) |> map_error(inspect))
      Ok(#(message, contains(tree, "{QUERY")))
    }
    _ -> Error("Expected a rewrite tree")
  }
}

fn cache(cached) {
  case cached {
    True -> CacheStatements(1)
    False -> NoStatementCache
  }
}

fn read_fault(reply: Result(a, Error(PostgresError))) {
  case reply {
    Error(problem) -> Ok(get_cause(problem).reason)
    Ok(_) -> Error("Expected a failed request")
  }
}

fn read_code(reply) {
  use reason <- try(read_fault(reply))
  case reason {
    Server(report) | SqlStatementFailed(_, report) ->
      Ok(sql_state_to_string(report.sql_state))
    other -> Error(inspect(other))
  }
}

fn backend(held) {
  one(query("SELECT pg_backend_pid()"), single(int), held) |> map_error(inspect)
}

fn simple(held) {
  read_tags("SELECT 1", held)
}

fn read_echo(held) {
  one(query("SELECT 'working'::text"), single(text), held) |> map_error(inspect)
}

fn with_settings(settings, run) {
  use pool <- try(
    settings |> set_pool_size(1) |> start_pool |> map_error(inspect),
  )
  let result = run_with_connection(pool, run:)
  stop_pool(pool)
  result |> map_error(inspect) |> flatten
}

fn close_and_run(proxy, held) {
  use _id <- try(backend(held))
  close_client(proxy)
  read_fault(one(query("SELECT 42"), single(int), held))
}

fn observe_gate(gate, held) {
  use problem <- try(read_fault(run_sql("SELECT pg_sleep(0.35)", held)))
  record_gate(gate)
  let second = start_announced_caller(fn() { run_sql("SELECT 1", held) })
  release_gate(gate)
  use caller <- try(second)
  use next <- try(caller_answer(caller))
  use Nil <- try(next |> map_error(inspect))
  Ok(#(problem, gate_events(gate)))
}

fn finish_connection(port, owner_exits) {
  let settings = config(port)
  case owner_exits {
    True ->
      start_in_ended_owner(fn() { start_connection(settings, options: "") })
      |> map_error(inspect)
      |> result.map(fn(result) { map_error(result, inspect) })
      |> flatten
      |> result.replace(Nil)
    False -> {
      use started <- try(
        start_connection(settings, options: "") |> map_error(inspect),
      )
      Ok(stop_connection(started))
    }
  }
}

@external(erlang, "erlang", "send")
fn send_unrelated(pid: Pid, message: BitArray) -> BitArray

@external(erlang, "erlang", "suspend_process")
fn suspend_session(pid: Pid) -> Bool
