//// Start a real two-member pool on a local forwarding endpoint. Delay
//// a specific catalog Parse, then issue another query before releasing
//// the first. All type rows come from PostgreSQL, including empty results.

import dream_errors.{get_cause}
import dream_postgres/config.{
  TimeoutAfter, set_cancel_timeout, set_pool_size, set_query_timeout,
}
import dream_postgres/error.{UnknownType, get_sql_state}
import dream_postgres/pool.{run_with_connection, start_pool, stop_pool}
import dream_postgres/query.{affected, query, run_sql}
import dream_postgres/raw.{type TypeDescription, StatementDescription}
import driver/servers.{first_driver_server}
import fixtures/catalog_peer.{read_statement_types}
import fixtures/column_description.{new}
import fixtures/query_peer.{encode_description}
import fixtures/server_pools.{config}
import gleam/erlang/process.{new_subject, receive, send, spawn_unlinked}
import gleam/int.{to_string}
import gleam/list.{find}
import gleam/result.{flatten, map_error, replace_error, try}
import gleam/string.{inspect}

/// A load observed on a socket, in order of arrival.
pub type Load {
  /// Shared built-in types.
  BuiltIns
  /// A type scoped to one session.
  UserType
}

/// A lookup by SQL expression or by a locally-created enum or composite.
pub type Lookup {
  /// Built-in int4.
  Integer
  /// Built-in text.
  StringValue
  /// Declare an enum in an uncommitted schema.
  Weather
  /// Declare a composite in a second uncommitted schema.
  Place
  /// A synthetic description whose OID has no corresponding row.
  Absent
}

/// The result of each public call.
pub type Observation {
  /// The selected type as returned to the interceptor.
  Found(TypeDescription)
  /// No type was present, even after a server lookup.
  Missing(Int)
}

/// Each snapshot is read from the gate at a different synchronization point.
pub type Race {
  /// The first caller waits until the second has an answer.
  Race(
    before: List(Load),
    blocked: List(Load),
    during: List(Load),
    first: Observation,
    second: Observation,
  )
}

type Gate

pub const absent_id = 4_294_967_000

/// Count catalog requests at a shared local endpoint during a pool lifetime test.
pub fn observe_catalogs(run) {
  use #(port, gate) <- try(start(first_driver_server.port, <<>>))
  let answer = run(port, fn() { loads(gate) })
  stop(gate)
  answer
}

/// Start with an empty or warmed built-in catalog and race two callers.
pub fn run_race(warm, first, second) {
  with_gate(2, fn(gate, pool) { race(gate, pool, warm, first, second) })
}

/// Observe a known type twice and an absent user type on the same backend.
pub fn read_loads() {
  with_gate(1, count_loads)
}

/// Disconnect the exact member which acquired a session-local type table.
pub fn after_disconnect() {
  with_gate(2, drop_member)
}

/// Record the second lookup and the sequence of queries on one member.
pub fn read_after(first, second) {
  with_gate(1, fn(gate, pool) { two_reads(gate, pool, first, second) })
}

/// Replay the exact OID from a rolled-back type on another pool.
/// Its stale description must never be visible there.
pub fn read_in_new_pool() {
  use value <- try(with_gate(1, first_type))
  case value {
    Found(item) -> check_fresh_pool(item.id)
    Missing(id) -> Error("No initial type for OID " <> to_string(id))
  }
}

/// PostgreSQL refuses a division, then the catalog read in the same transaction.
pub fn read_failures() {
  with_oid_gate(1, 23, read_in_transaction)
}

/// Hold a real catalog query until its deadline and cancellation have
/// elapsed. No CancelRequest is forwarded to the database by the gate.
pub fn expire_lookup() {
  with_limit(1, absent_id, 500, time_out_lookup)
}

fn two_reads(gate, pool, first, second) {
  use initial <- try(lookup(first, pool))
  use answer <- try(lookup(second, pool))
  use observed <- try(loads(gate))
  Ok(#(initial, answer, observed))
}

fn first_type(_gate, pool) {
  lookup(Weather, pool)
}

fn check_fresh_pool(id) {
  use observed <- try(with_oid_gate(1, id, read_new_type))
  Ok(#(observed, Missing(id)))
}

fn read_new_type(_gate, pool) {
  lookup(Absent, pool)
}

fn read_in_transaction(gate, pool) {
  use answer <- try(
    run_with_connection(pool, run: fail_transaction)
    |> map_error(inspect)
    |> flatten,
  )
  use observed <- try(loads(gate))
  Ok(#(answer, observed))
}

fn fail_transaction(held) {
  use Nil <- try(run_sql("BEGIN", held) |> map_error(inspect))
  let result = read_codes(held)
  use Nil <- try(run_sql("ROLLBACK", held) |> map_error(inspect))
  result
}

fn read_codes(held) {
  use division <- try(refused(run_sql("SELECT 1/0", held)))
  use failed_load <- try(
    refused(affected(query("SELECT NULL AS dream_failed"), held)),
  )
  Ok(#(division, failed_load))
}

fn refused(result) {
  case result {
    Error(failure) -> Ok(get_sql_state(failure))
    Ok(_) -> Error("Expected PostgreSQL to refuse the statement")
  }
}

fn with_gate(size, run) {
  with_oid_gate(size, absent_id, run)
}

fn time_out_lookup(gate, pool) {
  use Nil <- try(hold(gate))
  let result = affected(query("SELECT 1::int4"), pool)
  use Nil <- try(wait(gate))
  use observed <- try(loads(gate))
  use Nil <- try(release(gate))
  case result {
    Error(failure) -> Ok(#(get_cause(failure).reason, observed))
    Ok(_) -> Error("The catalog lookup unexpectedly completed")
  }
}

fn with_oid_gate(size, id, run) {
  with_limit(size, id, 10_000, run)
}

fn with_limit(size, id, milliseconds, run) {
  let missing =
    encode_description(StatementDescription([], [new("dream_absent", id)]))
  use #(port, gate) <- try(start(first_driver_server.port, missing))
  let answer = run_pool(port, gate, size, milliseconds, run)
  stop(gate)
  answer
}

fn run_pool(port, gate, size, milliseconds, run) {
  use pool <- try(
    config(port)
    |> set_pool_size(size)
    |> set_query_timeout(TimeoutAfter(milliseconds))
    |> set_cancel_timeout(500)
    |> start_pool
    |> map_error(inspect),
  )
  let result = run(gate, pool)
  stop_pool(pool)
  result
}

fn count_loads(gate, pool) {
  use _first <- try(lookup(Integer, pool))
  use _cached <- try(lookup(StringValue, pool))
  use absent <- try(lookup(Absent, pool))
  use observed <- try(loads(gate))
  Ok(#(absent, observed))
}

fn drop_member(gate, pool) {
  run_with_connection(pool, run: drop_held(gate, pool, _))
  |> map_error(inspect)
  |> flatten
}

fn drop_held(gate, pool, held) {
  use _first <- try(query_type(Weather, held))
  use Nil <- try(disconnect(gate))
  lookup(Integer, pool)
}

fn race(gate, pool, warm, first, second) {
  use Nil <- try(warm_catalog(pool, warm))
  use before <- try(loads(gate))
  use Nil <- try(hold(gate))
  let done = new_subject()
  spawn_unlinked(fn() { send(done, lookup(first, pool)) })
  let result = while_waiting(gate, pool, second)
  use Nil <- try(release(gate))
  use first <- try(
    receive(done, 5000)
    |> replace_error("The held query never ended")
    |> flatten,
  )
  use #(blocked, during, second) <- try(result)
  Ok(Race(before, blocked, during, first, second))
}

fn while_waiting(gate, pool, second) {
  use Nil <- try(wait(gate))
  use blocked <- try(loads(gate))
  use answer <- try(lookup(second, pool))
  use during <- try(loads(gate))
  Ok(#(blocked, during, answer))
}

fn warm_catalog(pool, warm) {
  case warm {
    True -> lookup(Integer, pool) |> result.replace(Nil)
    False -> Ok(Nil)
  }
}

fn lookup(kind, pool) {
  run_with_connection(pool, run: query_type(kind, _))
  |> map_error(inspect)
  |> flatten
}

fn query_type(kind, connection) {
  case kind {
    Integer -> inspect_type("SELECT 1::int4", "int4", connection)
    StringValue -> inspect_type("SELECT 'hi'::text", "text", connection)
    Weather -> create_type("weather", "ENUM ('sunny','rainy')", connection)
    Place -> create_type("place", "(street text, number int4)", connection)
    Absent -> absent(connection)
  }
}

fn absent(connection) {
  case affected(query("SELECT NULL AS dream_absent"), connection) {
    Error(failure) -> read_absence(get_cause(failure).reason)
    Ok(_) -> Error("The absent OID was accepted")
  }
}

fn read_absence(reason) {
  case reason {
    UnknownType(id) -> Ok(Missing(id))
    other -> Error("Expected an unknown OID: " <> inspect(other))
  }
}

fn create_type(name, definition, connection) {
  let schema = "dream_race_" <> to_string(unique_number())
  let qualified = schema <> "." <> name
  let sql =
    "BEGIN; CREATE SCHEMA "
    <> schema
    <> "; CREATE TYPE "
    <> qualified
    <> " AS "
    <> definition
  use Nil <- try(run_sql(sql, connection) |> map_error(inspect))
  let answer = inspect_type("SELECT NULL::" <> qualified, name, connection)
  use Nil <- try(run_sql("ROLLBACK", connection) |> map_error(inspect))
  answer
}

fn inspect_type(sql, name, connection) {
  use types <- try(read_statement_types(sql, connection))
  use item <- try(
    find(types, fn(item) { item.name == name })
    |> replace_error("Expected the interceptor to receive " <> name),
  )
  Ok(Found(item))
}

@external(erlang, "driver_connection_test_ffi", "unique_lock_key")
fn unique_number() -> Int

@external(erlang, "driver_catalog_gate_ffi", "start")
fn start(port: Int, missing: BitArray) -> Result(#(Int, Gate), String)

@external(erlang, "driver_catalog_gate_ffi", "stop")
fn stop(gate: Gate) -> Nil

@external(erlang, "driver_catalog_gate_ffi", "hold")
fn hold(gate: Gate) -> Result(Nil, String)

@external(erlang, "driver_catalog_gate_ffi", "wait")
fn wait(gate: Gate) -> Result(Nil, String)

@external(erlang, "driver_catalog_gate_ffi", "release")
fn release(gate: Gate) -> Result(Nil, String)

@external(erlang, "driver_catalog_gate_ffi", "loads")
fn loads(gate: Gate) -> Result(List(Load), String)

@external(erlang, "driver_catalog_gate_ffi", "disconnect")
fn disconnect(gate: Gate) -> Result(Nil, String)
