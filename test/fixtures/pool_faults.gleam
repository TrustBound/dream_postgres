//// Crash only processes in a dedicated OTP tree. Observe recovery through
//// queries made on the same application handle and through OTP exit reports.

import dream_errors.{type Error, get_cause}
import dream_postgres/codec.{int}
import dream_postgres/config.{
  set_cancel_timeout, set_pool_size, set_setup_timeout, user,
}
import dream_postgres/copy.{run_copy_to}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{
  type Connection, create_named_connection, create_pool_child, create_pool_name,
  run_with_connection,
}
import dream_postgres/query.{one, query, run_sql}
import dream_postgres/row.{single}
import dream_postgres/transaction.{
  create_rollback_failure, run_transaction, transaction,
}
import driver/servers.{first_driver_server}
import fixtures/server_pools.{config}
import fixtures/supervisors.{stop_supervisor, wait_for_restarts}
import gleam/dynamic.{type Dynamic}
import gleam/erlang/process.{type Pid}
import gleam/function.{identity}
import gleam/otp/static_supervisor.{OneForOne, add, new, start}
import gleam/result.{flatten, map_error, try}
import gleam/string.{inspect}

type Target {
  Abrupt
  Shutdown
  Worker
  Branch
}

/// Compare the first session with a second checkout inside the original
/// callback, and the second with the session after the callback returns.
pub fn read_interruption() {
  supervised(interrupt_held)
}

/// Signal shutdown to the connection process through OTP while it is checked out.
pub fn read_shutdown() {
  supervised(stop_held)
}

/// End a single managed worker and verify that its replacement connects.
pub fn read_worker_exit() {
  supervised(stop_worker)
}

/// Verify that the supervisor reports a failure and the name is usable again.
pub fn read_branch_exit() {
  supervised(stop_branch)
}

/// The session stops after BEGIN and before the callback returns.
pub fn read_lost_commit() {
  supervised(fn(root, pool) { run_commit(stop_session, root, pool) })
}

/// The callback finishes while the worker is suspended. No COMMIT can
/// reach PostgreSQL before the transaction state check times out.
pub fn read_stalled_commit() {
  let settings =
    config(first_driver_server.port)
    |> set_setup_timeout(1200)
    |> set_cancel_timeout(300)
  supervised_with(settings, fn(root, pool) {
    run_commit(pause_session, root, pool)
  })
}

/// A request on the same held handle after its worker exits must fail.
pub fn read_lost_statement() {
  supervised(fn(root, pool) {
    query_after_shutdown(root, pool, one(
      query("SELECT pg_backend_pid()"),
      single(int),
      _,
    ))
  })
}

/// A simple query on a held connection must see the same lost process.
pub fn read_lost_command() {
  supervised(fn(root, pool) {
    query_after_shutdown(root, pool, run_sql("SELECT 1", _))
  })
}

/// Start a COPY after the checked out session has stopped.
pub fn read_lost_copy() {
  use root, pool <- supervised
  query_after_shutdown(root, pool, run_copy_to(
    query("SELECT 1"),
    _,
    read: single(int),
    from: 0,
    with: add_count,
  ))
}

/// Read a live session's OTP status as an operator would see it.
pub fn read_session_status() {
  use root, pool <- supervised_with(status_settings(), _)
  use _id <- try(backend(pool))
  with_session(root, printed_status)
}

/// Read both OTP supervisors after a successful login.
pub fn read_supervisor_status() {
  use root, pool <- supervised_with(status_settings(), _)
  use _id <- try(backend(pool))
  read_supervisors(root)
}

/// Check out the only connection and identify its process via the owned
/// OTP tree. The callback uses the public handle and ordinary OTP operations.
pub fn run_observed_session(options, run) {
  use root, pool <- supervised_with(options, _)
  use _ready <- try(backend(pool))
  run_with_connection(pool, run: check_session(root, run, _))
  |> map_error(inspect)
  |> flatten
}

fn check_session(root, run, held) {
  with_session(root, run(held, _)) |> flatten
}

// This account's user name differs from its password. Only the password
// would produce the exact binary <<"dream">> in a status report.
fn status_settings() {
  config(first_driver_server.port) |> user("dream_md5")
}

@external(erlang, "driver_parity_ffi", "printed_status")
fn printed_status(pid: Pid) -> String

@external(erlang, "pool_fault_ffi", "read_supervisors")
fn read_supervisors(root: Pid) -> Result(String, String)

fn query_after_shutdown(root, pool, run) {
  run_with_connection(pool, run: read_stopped(root, run, _))
  |> map_error(inspect)
  |> flatten
}

fn read_stopped(
  root,
  run: fn(Connection) -> Result(a, Error(PostgresError)),
  held,
) {
  use _initial <- try(backend(held))
  use _exit <- try(interrupt(root, Shutdown))
  case run(held) {
    Error(failure) -> Ok(get_cause(failure).reason)
    Ok(_) -> Error("A held connection silently changed backends")
  }
}

fn run_commit(interrupt_session, root, pool) {
  use _ready <- try(backend(pool))
  use response <- try(
    with_session(root, fn(session) {
      let plan =
        transaction(
          pool,
          database: identity,
          rollback_also_failed: create_rollback_failure,
        )
      run_transaction(plan, fn(_held) {
        interrupt_session(session)
        Ok(Nil)
      })
    }),
  )
  case response {
    Error(failure) -> {
      let cause = get_cause(failure)
      Ok(#(cause.sql, cause.reason))
    }
    Ok(_) -> Error("Unexpected COMMIT after session interruption")
  }
}

@external(erlang, "pool_fault_ffi", "with_session")
fn with_session(root: Pid, run: fn(Pid) -> a) -> Result(a, String)

@external(erlang, "erlang", "suspend_process")
fn pause(pid: Pid) -> Bool

fn pause_session(pid) {
  let _suspended = pause(pid)
  Nil
}

@external(erlang, "driver_listener_test_ffi", "stop_connection_process")
fn stop_session(pid: Pid) -> Nil

fn supervised(run) {
  supervised_with(config(first_driver_server.port), run)
}

fn supervised_with(options, run) {
  let name = create_pool_name("owned_tree")
  let settings = options |> set_pool_size(1)
  use child <- try(create_pool_child(settings, name:) |> map_error(inspect))
  use supervisor <- try(
    new(OneForOne) |> add(child) |> start |> map_error(inspect),
  )
  let result = run(supervisor.pid, create_named_connection(name))
  stop_supervisor(supervisor.pid)
  result
}

fn backend(pool) {
  one(query("SELECT pg_backend_pid()"), single(int), pool) |> map_error(inspect)
}

fn interrupt_held(root, pool) {
  use #(first, second) <- try(
    run_with_connection(pool, run: check_while_held(root, pool, _))
    |> map_error(inspect)
    |> flatten,
  )
  use final <- try(backend(pool))
  Ok(#(first != second, second == final))
}

fn check_while_held(root, pool, held) {
  use first <- try(backend(held))
  use _exit <- try(interrupt(root, Abrupt))
  use second <- try(backend(pool))
  Ok(#(first, second))
}

fn stop_held(root, pool) {
  use initial <- try(
    run_with_connection(pool, run: close_session(root, _))
    |> map_error(inspect)
    |> flatten,
  )
  use next <- try(backend(pool))
  Ok(initial != next)
}

fn close_session(root, held) {
  use initial <- try(backend(held))
  use _exit <- try(interrupt(root, Shutdown))
  Ok(initial)
}

fn stop_worker(root, pool) {
  use initial <- try(backend(pool))
  use _exit <- try(interrupt(root, Worker))
  use next <- try(backend(pool))
  Ok(initial != next)
}

fn stop_branch(root, pool) {
  use initial <- try(backend(pool))
  use reason <- try(interrupt(root, Branch))
  wait_for_restarts(root)
  use next <- try(backend(pool))
  Ok(#(initial != next, reason))
}

@external(erlang, "pool_fault_ffi", "interrupt")
fn interrupt(root: Pid, target: Target) -> Result(Dynamic, String)

fn add_count(total, count) {
  total + count
}
