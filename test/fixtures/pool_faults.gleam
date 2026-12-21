//// Crash only processes in a dedicated OTP tree. Observe recovery through
//// queries made on the same application handle and through OTP exit reports.

import dream_postgres/codec.{int}
import dream_postgres/config.{set_pool_size}
import dream_postgres/pool.{
  create_named_connection, create_pool_child, create_pool_name,
  run_with_connection,
}
import dream_postgres/query.{one, query}
import dream_postgres/row.{single}
import driver/servers.{first_driver_server}
import fixtures/server_pools.{config}
import fixtures/supervisors.{stop_supervisor, wait_for_restarts}
import gleam/dynamic.{type Dynamic}
import gleam/erlang/process.{type Pid}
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

fn supervised(run) {
  let name = create_pool_name("owned_tree")
  let settings = config(first_driver_server.port) |> set_pool_size(1)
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
