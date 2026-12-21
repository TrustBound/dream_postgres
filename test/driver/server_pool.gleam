//// Pool lifecycle fixtures. Each session owns its control connection
//// and its event subject. The teardown closes both database sessions.

import dream_postgres/internal/driver/connection.{stop}
import dream_postgres/internal/driver/connection/call.{type Connection}
import dream_postgres/internal/driver/connection/outcome.{type Outcome}
import dream_postgres/internal/driver/connection/request_failure.{
  type SimpleQueryError,
}
import dream_postgres/internal/driver/connection/settings.{type ConnectionConfig}
import dream_postgres/internal/driver/connection/simple_query.{run_simple_query}
import dream_postgres/internal/driver/connection/statement.{statement}
import dream_postgres/internal/driver/deadline.{Within}
import dream_postgres/internal/driver/pool
import dream_postgres/internal/driver/pool/holds.{hold}
import dream_postgres/internal/driver/pool/pool_event.{type PoolEvent}
import dream_postgres/internal/driver/pool/pool_failure.{type HoldError}
import dream_postgres/internal/driver/pool/pool_message.{
  type Pool, type PoolMessage,
}
import dream_postgres/internal/driver/pool/pool_settings.{
  type PoolConfig, PoolConfig,
}
import dream_test/context.{type Context, setup}
import driver/server_connection.{
  type ActOutcome, act_setup, advisory_lock_sql, backend_pid, connection_config,
  pid_of, run_control_simple_query, start_connection,
}
import driver/servers.{type Server}
import fixtures/identity_sink.{identity_sink}
import gleam/erlang/process.{
  type Down, type ExitMessage, type ExitReason, type Name, type Pid,
  type Subject, kill, new_name, new_selector, new_subject, receive,
  select_specific_monitor, select_trapped_exits, selector_receive, send,
  spawn_unlinked, trap_exits,
}
import gleam/int.{to_string}
import gleam/list
import gleam/option.{None, Some}
import gleam/otp/static_supervisor.{OneForOne, add, new, start}
import gleam/otp/supervision.{type ChildSpecification}
import gleam/result.{flatten, map, map_error, replace, try}
import gleam/string.{inspect}

/// A pool, the events of its members, a control connection straight
/// to the server, and an advisory lock key that no other test uses.
pub type PoolSession {
  PoolSession(
    pool: Pool(Nil),
    control: Connection(String),
    /// The events of the pool's members.
    pool_events: Subject(PoolEvent),
    lock_key: Int,
  )
}

// A caller that holds a connection --------------------------------------------

/// A process, not linked to the test, that holds a connection of a pool
/// until `release_holder`, or 10 seconds at most, with
/// what `prepare` gave on the connection.
pub type Holder(prepared) {
  Holder(
    prepared: prepared,
    release: Subject(Nil),
    answer: Subject(Result(Result(Nil, Nil), HoldError)),
    pid: Pid,
  )
}

// A pool under a name ---------------------------------------------------------

/// A pool under a name and a supervisor, a handle of the name, the config
/// of the pool, the subject that ends the owner of the supervisor, and the
/// supervisor.
pub type NamedPool {
  NamedPool(
    name: Name(PoolMessage(String)),
    handle: Pool(String),
    config: PoolConfig(String),
    owner: Subject(Nil),
    supervisor: Pid,
    /// The events of each pool that the supervisor starts under the name.
    pool_events: Subject(PoolEvent),
  )
}

// Configs ---------------------------------------------------------------------

/// The settings of a pool of connections with `connection`, with no health
/// check in the time of a test, and deadlines of 5 seconds.
pub fn pool_config(connection: ConnectionConfig(String)) -> PoolConfig(Nil) {
  PoolConfig(
    connection:,
    health_check_interval_milliseconds: 60_000,
    health_check_deadline_milliseconds: 5000,
    rollback_deadline_milliseconds: 5000,
    shutdown_deadline_milliseconds: 5000,
    events: None,
    attachment: Nil,
  )
}

/// The settings of a pool of connections as `dream` to localhost on
/// `port`.
pub fn dream_pool_config(port: Int) -> Result(PoolConfig(Nil), String) {
  connection_config(port) |> map(pool_config)
}

// Started pools ---------------------------------------------------------------

/// Starts a pool of `size` connections with `config`.
pub fn start_pool(
  config: PoolConfig(attachment),
  size: Int,
) -> Result(Pool(attachment), String) {
  pool.start(config, size)
  |> map_error(fn(error) { "could not start a pool: " <> inspect(error) })
}

/// Stops the pool with a deadline of 1 second for its holds. A pool that
/// stopped already stays stopped.
pub fn stop_pool(pool: Pool(attachment)) -> Result(Nil, String) {
  Ok(pool.stop(pool, 1000))
}

/// Starts a pool of `size` connections with `config`, with its events sent
/// to a new subject, and a control connection to `server`.
pub fn start_pool_session(
  config: Result(PoolConfig(Nil), String),
  size: Int,
  server: Server,
) -> Result(PoolSession, String) {
  use config <- try(config)
  let pool_events = new_subject()
  use started <- try(start_pool(
    PoolConfig(..config, events: Some(identity_sink(pool_events))),
    size,
  ))
  {
    use control <- try(start_connection(server.port))
    let lock_key = unique_lock_key()
    Ok(PoolSession(pool: started, control:, pool_events:, lock_key:))
  }
  |> map_error(stop_pool_after_error(started, _))
}

/// Stops the pool and gives `error`: for a setup that fails after it
/// started the pool.
pub fn stop_pool_after_error(pool: Pool(attachment), error: String) -> String {
  pool.stop(pool, 1000)
  error
}

/// Stops the pool and the control connection. A teardown for `after_each`
/// and for the context setup.
pub fn stop_pool_session(session: PoolSession) -> Result(Nil, String) {
  pool.stop(session.pool, 1000)
  Ok(stop(session.control))
}

/// The context of a describe whose tests each get a pool: one pool of one
/// connection to `server` for the tree, which gives the context its first
/// value. `start_test_pool` gives each test its own.
///
/// ```gleam
/// describe("pool", pool_session_setup(first_driver_server), [
///   before_each(start_test_pool(1, first_driver_server)),
///   after_each(stop_pool_session),
///   it("holds a backend", fn(session: PoolSession) {
///     held_backend_pid(session.pool)
///     |> should
///     |> be_ok
///     |> or_fail_with("Expected a backend")
///   }),
/// ])
/// ```
pub fn pool_session_setup(server: Server) -> Context(PoolSession) {
  setup(
    setup: fn() {
      start_pool_session(dream_pool_config(server.port), 1, server)
    },
    teardown: stop_pool_session,
  )
}

/// A `before_each` hook that starts a pool of `size` connections as
/// `dream` to `server` for the test.
pub fn start_test_pool(
  size: Int,
  server: Server,
) -> fn(PoolSession) -> Result(PoolSession, String) {
  start_test_pool_configured(dream_pool_config(server.port), size, server)
}

/// A `before_each` hook that starts a pool of `size` connections with
/// `config` for the test, with a control connection to `server`.
pub fn start_test_pool_configured(
  config: Result(PoolConfig(Nil), String),
  size: Int,
  server: Server,
) -> fn(PoolSession) -> Result(PoolSession, String) {
  fn(_tree_session) { start_pool_session(config, size, server) }
}

// One act for several tests ---------------------------------------------------

/// An `act_setup` whose act runs on a new pool session of one connection
/// to `server`.
///
/// ```gleam
/// describe("a drain", pool_act_setup(first_driver_server, drain), [
///   it("refuses a checkout", fn(shared: ActOutcome(PoolSession, Drained)) {
///     shared.outcome.refused
///     |> should
///     |> be_error
///     |> be_equal(PoolStopped)
///     |> or_fail_with("Expected PoolStopped")
///   }),
/// ])
/// ```
pub fn pool_act_setup(
  server: Server,
  run act: fn(PoolSession) -> Result(outcome, String),
) -> Context(ActOutcome(PoolSession, outcome)) {
  act_setup(
    start: fn() {
      start_pool_session(dream_pool_config(server.port), 1, server)
    },
    stop: stop_pool_session,
    act:,
  )
}

// Holds -----------------------------------------------------------------------

/// Holds a connection of the pool for `callback`, with a deadline of 5
/// seconds, and gives what the callback gave.
pub fn hold_connection(
  pool: Pool(attachment),
  callback: fn(Connection(String)) -> Result(value, String),
) -> Result(value, String) {
  hold(pool, 5000, callback)
  |> map_error(fn(error) { "could not hold a connection: " <> inspect(error) })
  |> flatten
}

/// The backend process ID of a connection that the pool hands out.
pub fn held_backend_pid(pool: Pool(attachment)) -> Result(String, String) {
  hold_connection(pool, backend_pid)
}

/// Gives the backend process ID, and stops the connection.
pub fn stop_on_backend(
  connection: Connection(String),
) -> Result(String, String) {
  use pid <- try(backend_pid(connection))
  stop(connection)
  Ok(pid)
}

/// The callback of a hold that kills the process of its connection, and
/// holds again inside the hold: it gives the backend process IDs of the
/// killed connection and of the one that the pool hands out after it.
pub fn kill_and_hold_again(
  pool: Pool(attachment),
) -> fn(Connection(String)) -> Result(#(String, String), String) {
  fn(connection) {
    use first <- try(backend_pid(connection))
    kill_connection(connection)
    use second <- try(held_backend_pid(pool))
    Ok(#(first, second))
  }
}

/// The call that holds a connection of the pool and runs the simple query `sql`
/// on it, for `start_caller`.
pub fn simple_query_in_hold(
  pool: Pool(attachment),
  sql: String,
) -> fn() ->
  Result(Result(List(Outcome(String)), SimpleQueryError(String)), HoldError) {
  fn() { hold(pool, 5000, run_simple_query(statement(sql), Within(5000), _)) }
}

/// Starts a holder of a connection of the pool, runs `prepare` on the
/// connection, and waits until it did. An error after 5 seconds.
pub fn start_holder(
  pool: Pool(attachment),
  prepare: fn(Connection(String)) -> prepared,
) -> Result(Holder(prepared), String) {
  let ready = new_subject()
  let answer = new_subject()
  let pid =
    spawn_unlinked(fn() {
      send(answer, hold(pool, 5000, keep_held(prepare, ready, _)))
    })
  receive(ready, 5000)
  |> map(fn(held) { Holder(held.0, held.1, answer, pid) })
  |> map_error(fn(_timeout) {
    kill(pid)
    "the holder got no connection within 5 seconds"
  })
}

/// Starts a holder of a connection of the pool that does nothing with the
/// connection.
pub fn start_idle_holder(
  pool: Pool(attachment),
) -> Result(Holder(Nil), String) {
  start_holder(pool, fn(_connection) { Nil })
}

/// Ends the hold of the holder, and waits until the hold ended.
pub fn release_holder(holder: Holder(prepared)) -> Result(Nil, String) {
  send(holder.release, Nil)
  case receive(holder.answer, 5000) {
    Ok(Ok(Ok(Nil))) -> Ok(Nil)
    other -> {
      kill(holder.pid)
      Error("the holder did not end its hold: " <> inspect(other))
    }
  }
}

/// A hook that takes the advisory lock `session.lock_key` on the control
/// connection. The stop of the control connection gives the lock back.
pub fn hold_pool_lock(session: PoolSession) -> Result(PoolSession, String) {
  run_control_simple_query(advisory_lock_sql(session.lock_key), session.control)
  |> replace(session)
}

/// Gives back the advisory lock `session.lock_key` of the control
/// connection.
pub fn release_pool_lock(session: PoolSession) -> Result(Nil, String) {
  run_control_simple_query(
    "SELECT pg_advisory_unlock(" <> to_string(session.lock_key) <> ")",
    session.control,
  )
}

/// Starts a pool of one connection with `config` in a process that traps
/// exits, kills the supervisor of the pool's members, and gives the exit
/// reason of the pool. An error after 5 seconds.
pub fn exit_after_supervisor_kill(
  config: PoolConfig(attachment),
) -> Result(ExitReason, String) {
  let exits = new_subject()
  spawn_unlinked(fn() { kill_supervisor(config, exits) })
  receive(exits, 5000)
  |> map_error(fn(_timeout) { "the owner gave no exit within 5 seconds" })
  |> flatten
}

/// Starts a supervisor of a pool with no database under a new name, in an
/// owner process that is not linked to the test. Its connection settings
/// name `port` on localhost, where nothing listens, so any dial would
/// fail with a `MemberConnectFailed` event.
pub fn start_pool_without_database(port: Int) -> Result(NamedPool, String) {
  use config <- try(dream_pool_config(port))
  let pool_events = new_subject()
  let name = new_name("pool_test_without_database")
  let config =
    PoolConfig(
      ..config,
      events: Some(identity_sink(pool_events)),
      attachment: "the settings of a pool with no database",
    )
  start_named_child(
    pool.supervised_without_database(config, name),
    name,
    config,
    pool_events,
  )
}

/// Ends the owner of the supervisor, and waits until the supervisor and
/// its pool are down. A teardown for `after_each` and for the context
/// setup.
pub fn stop_named_pool(named: NamedPool) -> Result(Nil, String) {
  let monitor = process.monitor(named.supervisor)
  send(named.owner, Nil)
  new_selector()
  |> select_specific_monitor(monitor, down_reason)
  |> selector_receive(20_000)
  |> replace(Nil)
  |> map_error(fn(_timeout) { "the supervisor did not stop in 20 seconds" })
}

// The processes inside a pool -------------------------------------------------

/// The supervisor of the members of the pool.
@external(erlang, "pool_test_ffi", "supervisor_of")
pub fn supervisor_of(pool: Pool(attachment)) -> Result(Pid, String)

/// Kills the first member process of the pool, and waits until it is
/// down.
pub fn kill_member(pool: Pool(attachment)) -> Result(Nil, String) {
  use members <- try(pool_members(pool))
  use member <- try(
    list.first(members) |> map_error(fn(_nil) { "the pool has no members" }),
  )
  kill_and_wait(member)
}

/// Kills the process of the connection, as a bug would.
pub fn kill_connection(connection: Connection(String)) -> Nil {
  kill(pid_of(connection))
}

// Waiting without a sleep -----------------------------------------------------

/// Waits for the pool event `wanted`, and drops the events before it.
pub fn wait_for_pool_event(
  pool_events: Subject(PoolEvent),
  wanted: PoolEvent,
) -> Result(Nil, String) {
  case receive(pool_events, 5000) {
    Ok(event) if event == wanted -> Ok(Nil)
    Ok(_other) -> wait_for_pool_event(pool_events, wanted)
    Error(Nil) -> Error("no " <> inspect(wanted) <> " within 5 seconds")
  }
}

/// The next pool event.
pub fn next_pool_event(
  pool_events: Subject(PoolEvent),
) -> Result(PoolEvent, String) {
  receive(pool_events, 5000)
  |> map_error(fn(_timeout) { "no pool event within 5 seconds" })
}

@external(erlang, "driver_connection_test_ffi", "unique_lock_key")
fn unique_lock_key() -> Int

fn keep_held(
  prepare: fn(Connection(String)) -> prepared,
  ready: Subject(#(prepared, Subject(Nil))),
  connection: Connection(String),
) -> Result(Nil, Nil) {
  let release = new_subject()
  send(ready, #(prepare(connection), release))
  receive(release, 10_000)
}

fn kill_supervisor(
  config: PoolConfig(attachment),
  exits: Subject(Result(ExitReason, String)),
) -> Nil {
  trap_exits(True)
  let reason = {
    use started <- try(start_pool(config, 1))
    use supervisor <- try(supervisor_of(started))
    kill(supervisor)
    new_selector()
    |> select_trapped_exits(exit_reason)
    |> selector_receive(5000)
    |> map_error(fn(_timeout) { "the pool did not exit within 5 seconds" })
  }
  send(exits, reason)
}

fn exit_reason(exit: ExitMessage) -> ExitReason {
  exit.reason
}

fn start_named_child(
  child: ChildSpecification(Pool(String)),
  name: Name(PoolMessage(String)),
  config: PoolConfig(String),
  pool_events: Subject(PoolEvent),
) -> Result(NamedPool, String) {
  let started = new_subject()
  spawn_unlinked(fn() { supervise_pool(child, started) })
  use #(supervisor, owner) <- try(
    receive(started, 5000)
    |> map_error(fn(_timeout) { "the owner gave no supervisor in 5 seconds" })
    |> flatten,
  )
  Ok(NamedPool(
    name:,
    handle: pool.create_from_name(name),
    config:,
    owner:,
    supervisor:,
    pool_events:,
  ))
}

fn supervise_pool(
  child: ChildSpecification(Pool(attachment)),
  started: Subject(Result(#(Pid, Subject(Nil)), String)),
) -> Result(Nil, Nil) {
  trap_exits(True)
  let owner = new_subject()
  send(
    started,
    new(OneForOne)
      |> add(child)
      |> start
      |> map(fn(supervisor) { #(supervisor.pid, owner) })
      |> map_error(fn(error) {
        "could not start the supervisor: " <> inspect(error)
      }),
  )
  receive(owner, 60_000)
}

@external(erlang, "pool_test_ffi", "members_of")
fn pool_members(pool: Pool(attachment)) -> Result(List(Pid), String)

fn kill_and_wait(pid: Pid) -> Result(Nil, String) {
  let monitor = process.monitor(pid)
  kill(pid)
  new_selector()
  |> select_specific_monitor(monitor, down_reason)
  |> selector_receive(5000)
  |> replace(Nil)
  |> map_error(fn(_timeout) { "the process did not exit within 5 seconds" })
}

fn down_reason(down: Down) -> ExitReason {
  down.reason
}
