//// Faults during a COPY call. The held public checkout remains with the
//// test while a short-lived caller or its unique supervised session exits.

import dream_errors.{type Error, get_cause}
import dream_postgres/codec.{bytea, field, int}
import dream_postgres/config.{
  TimeoutAfter, set_cancel_timeout, set_query_timeout, set_setup_timeout,
}
import dream_postgres/copy.{run_copy_from, run_copy_to}
import dream_postgres/error.{type PostgresError}
import dream_postgres/query.{one, query, run_sql}
import dream_postgres/row.{single}
import dream_postgres/table.{table}
import driver/servers.{first_driver_server}
import fixtures/live_query.{run_session}
import fixtures/pool_faults.{run_observed_session}
import fixtures/server_pools.{config}
import gleam/bit_array.{from_string}
import gleam/erlang/process.{
  type Pid, kill, new_subject, receive, send, sleep, sleep_forever,
  spawn_unlinked,
}
import gleam/result.{map_error, replace_error, try}
import gleam/string.{inspect, repeat}

/// Test actions performed after COPY has started.
pub type Interruption {
  /// The application dies in a callback.
  EndCaller
  /// The session is stopped through OTP.
  EndSession(Pid)
  /// The session cannot reply before the wait expires.
  PauseSession(Pid)
  /// The callback outlives the server deadline.
  Delay
}

const create = "CREATE TEMP TABLE incoming (contents bytea)"

/// A suspended session is resumed by the owned session guard even on error.
pub fn read_interrupted(stopping, writing) {
  use held, session <- run_observed_session(short_settings(), _)
  use Nil <- try(run_sql(create, held) |> map_error(inspect))
  let action = case stopping {
    True -> EndSession(session)
    False -> PauseSession(session)
  }
  read_failure(run_stream(held, action, writing, new_subject()))
}

/// Holding a row across the query deadline must cancel the export.
pub fn read_slow_export() {
  use held, _session <- run_observed_session(short_settings(), _)
  read_failure(run_stream(held, Delay, False, new_subject()))
}

/// Terminate the process only after it sent one full batch or consumed
/// the first server row. The next query must run on the original backend.
pub fn read_ended_caller(writing) {
  use held <- run_session(first_driver_server.port, _)
  use Nil <- try(run_sql(create, held) |> map_error(inspect))
  use before <- try(backend(held))
  let signal = new_subject()
  let caller =
    spawn_unlinked(fn() { run_stream(held, EndCaller, writing, signal) })
  let entered = receive(signal, 3000)
  kill(caller)
  use Nil <- try(entered |> replace_error("The caller never entered COPY"))
  use after <- try(backend(held))
  use count <- try(
    one(query("SELECT count(*)::int4 FROM incoming"), single(int), held)
    |> map_error(inspect),
  )
  Ok(#(before == after, count))
}

fn backend(held) {
  one(query("SELECT pg_backend_pid()"), single(int), held) |> map_error(inspect)
}

fn short_settings() {
  config(first_driver_server.port)
  |> set_query_timeout(TimeoutAfter(300))
  |> set_setup_timeout(1200)
  |> set_cancel_timeout(200)
}

fn run_stream(held, action, writing, signal) {
  case writing {
    True ->
      run_copy_from(
        held,
        into: table("incoming"),
        columns: ["contents"],
        rows: [1, 2, 3],
        write: write_row(action, signal, _),
      )
    False ->
      run_copy_to(
        query("SELECT n FROM generate_series(1,10000) n"),
        held,
        read: single(int),
        from: 0,
        with: fn(count, value) { read_row(action, signal, count, value) },
      )
  }
}

// The header and the first two rows cross the 64 KiB chunk boundary
// before the application starts to construct the third row.
fn write_row(action, signal, index) {
  case index {
    3 -> interrupt(action, signal)
    _ -> Nil
  }
  [field(bytea, from_string(repeat("x", 40_000)))]
}

fn read_row(action, signal, count, _value) {
  case count {
    0 -> interrupt(action, signal)
    _ -> Nil
  }
  count + 1
}

fn interrupt(action, signal) {
  case action {
    EndCaller -> wait_for_exit(signal)
    EndSession(pid) -> stop_session(pid)
    PauseSession(pid) -> pause_session(pid)
    Delay -> sleep(700)
  }
}

fn wait_for_exit(signal) {
  send(signal, Nil)
  sleep_forever()
}

fn pause_session(pid) {
  let _suspended = suspend_session(pid)
  Nil
}

@external(erlang, "erlang", "suspend_process")
fn suspend_session(pid: Pid) -> Bool

@external(erlang, "driver_listener_test_ffi", "stop_connection_process")
fn stop_session(pid: Pid) -> Nil

fn read_failure(result: Result(a, Error(PostgresError))) {
  case result {
    Error(error) -> Ok(get_cause(error).reason)
    Ok(_) -> Error("Expected the interrupted stream to fail")
  }
}
