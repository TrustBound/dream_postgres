//// Verify the named connection across startup, a supervisor restart and
//// shutdown. Playback never attempts a network connection, even on restart.

import dream_errors.{get_cause}
import dream_postgres/boot_check.{command_check, validate_queries}
import dream_postgres/config.{Stopping, record, set_pool_events, set_pool_size}
import dream_postgres/error.{type Reason}
import dream_postgres/pool.{
  create_named_connection, create_pool_child, create_pool_name,
  run_with_connection, stop_pool,
}
import dream_postgres/query.{query, run_sql}
import dream_postgres/recorder.{stop}
import driver/fake_server.{free_port}
import driver/server_supervisor.{first_child_restart_type, restart_first_child}
import driver/servers.{first_driver_server}
import fixtures/no_database.{start_empty_recorder}
import fixtures/server_pools.{config}
import fixtures/supervisors.{restart_named_pool, stop_supervisor}
import gleam/erlang/process.{new_subject, receive, send, spawn_unlinked}
import gleam/otp/static_supervisor.{OneForOne, add, new, start}
import gleam/result.{map_error, replace_error, try}
import gleam/string.{inspect}

/// Observations on the same public handle before and after a restart.
pub type Playback {
  /// The two misses share the exact SQL. No query reaches the network.
  Playback(
    first: Reason,
    after: Reason,
    verify: Reason,
    policy: String,
    quiet: Bool,
  )
}

/// The named child uses an empty recording, even after a restart.
pub fn read_playback() {
  use recorder <- try(start_empty_recorder())
  let events = new_subject()
  let client =
    config(free_port()) |> record(recorder) |> set_pool_events(events)
  let result =
    supervised(client, fn(supervisor, pool) {
      inspect_playback(events, supervisor, pool)
    })
  stop(recorder)
  result
}

/// Kill the pool while its callback is running. The result must survive
/// the lost manager and the next query must use its replacement.
pub fn read_interruption() {
  let settings = config(first_driver_server.port) |> set_pool_size(1)
  supervised(settings, check_interruption)
}

/// End the supervised child from inside a checkout and use the same handle.
pub fn read_stopped() {
  let events = new_subject()
  let client =
    config(first_driver_server.port)
    |> set_pool_size(1)
    |> set_pool_events(events)
  supervised(client, fn(_supervisor, pool) { stop_inside(events, pool) })
}

fn supervised(settings, run) {
  let name = create_pool_name("check_supervised_session")
  use child <- try(create_pool_child(settings, name:) |> map_error(inspect))
  use started <- try(
    new(OneForOne) |> add(child) |> start |> map_error(inspect),
  )
  let result = run(started.pid, create_named_connection(name))
  stop_supervisor(started.pid)
  result
}

fn inspect_playback(events, supervisor, pool) {
  use policy <- try(first_child_restart_type(supervisor))
  use first <- try(refusal(pool))
  use verify <- try(verify_recording(pool))
  use _quiet <- try(no_events(events))
  use Nil <- try(restart_first_child(supervisor))
  use Nil <- try(wait_for_stop(events, 0))
  use after <- try(refusal(pool))
  use quiet <- try(no_events(events))
  Ok(Playback(first, after, verify, policy, quiet))
}

fn no_events(events) {
  case receive(events, 0) {
    Ok(event) -> Error("Unexpected database event: " <> inspect(event))
    Error(Nil) -> Ok(True)
  }
}

fn verify_recording(pool) {
  case validate_queries([[command_check(query("DELETE FROM jobs"))]], pool) {
    Error([failure]) -> Ok(get_cause(failure).reason)
    other ->
      Error("Expected one failure for a missing database: " <> inspect(other))
  }
}

fn refusal(pool) {
  case run_sql("SELECT 1", pool) {
    Error(failure) -> Ok(get_cause(failure).reason)
    Ok(_) -> Error("A query reached a database unexpectedly")
  }
}

fn check_interruption(supervisor, pool) {
  use answer <- try(
    run_with_connection(pool, run: interrupt(supervisor, _))
    |> map_error(inspect),
  )
  use value <- try(answer)
  use Nil <- try(run_sql("SELECT 2", pool) |> map_error(inspect))
  Ok(value)
}

fn interrupt(supervisor, held) {
  use Nil <- try(run_sql("SELECT 1", held) |> map_error(inspect))
  use Nil <- try(restart_named_pool(supervisor))
  Ok("original result")
}

fn stop_inside(events, pool) {
  let done = new_subject()
  use result <- try(
    run_with_connection(pool, run: stop_child(events, pool, done, _))
    |> map_error(inspect),
  )
  use reply <- try(result)
  use Nil <- try(receive(done, 2000) |> replace_error("Pool did not drain"))
  use reason <- try(refusal(pool))
  Ok(#(reply, reason))
}

fn stop_child(events, pool, done, held) {
  use Nil <- try(run_sql("SELECT 1", held) |> map_error(inspect))
  spawn_unlinked(fn() { send(done, stop_pool(pool)) })
  use Nil <- try(wait_for_stop(events, 10))
  use Nil <- try(run_sql("SELECT 2", held) |> map_error(inspect))
  Ok("stopped")
}

fn wait_for_stop(events, left) {
  case receive(events, 2000) {
    Ok(Stopping) -> Ok(Nil)
    Ok(_) if left > 0 -> wait_for_stop(events, left - 1)
    other ->
      Error(
        "Expected shutdown before returning the connection: " <> inspect(other),
      )
  }
}
