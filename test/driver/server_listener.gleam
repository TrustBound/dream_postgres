//// Test fixtures that start listeners on the driver servers, and the steps
//// that a listener test makes on its control connection: send a
//// notification, read the listener's last statement, and end the
//// listener's backend. Each listener has a unique probe channel, so the
//// control connection finds its session in `pg_stat_activity`.
////
//// Each fixture that can fail gives a `Result` with a text error, so a
//// setup of dream_test reports the failure as a failed setup. The hooks
//// are for `dream_test/unit_context`: a describe gets its first context
//// from `listener_session_setup`, each test starts its own listener and
//// control connection in `before_each` and stops them in `after_each`.
//// The shared servers keep a session open until it ends, so every start
//// has a stop.

import dream_postgres/codec.{text}
import dream_postgres/config.{
  type Config, TimeoutAfter, set_cancel_timeout, set_pool_size,
  set_query_timeout, set_reconnect_delays, set_reconnect_strategy,
  set_setup_timeout,
}
import dream_postgres/listener.{
  type ListenMessage, type Listener, type Subscription, listen, start_listener,
  stop_listener, unlisten,
}
import dream_postgres/pool.{type Connection, start_pool, stop_pool}
import dream_postgres/query.{one, query}
import dream_postgres/row.{single}
import dream_test/context.{type Context, setup}
import driver/listener_gate.{type Gate, start_gate, stop_gate}
import driver/proxy.{type Proxy, start_proxy, stop_proxy}
import driver/reconnect_server.{
  kill_linked_process, start_watched_silent_server, wait_for_connection,
}
import driver/servers.{type Server}
import fixtures/backoff_strategies.{capped_delay}
import fixtures/now_milliseconds.{now_milliseconds}
import fixtures/server_pools.{config}
import gleam/bit_array.{byte_size}
import gleam/erlang/process.{
  type Pid, type Subject, new_subject, receive, send, spawn_unlinked, trap_exits,
}
import gleam/int.{parse, to_string}
import gleam/result.{map, map_error, replace, replace_error, try}
import gleam/string.{inspect, replace as replace_text}

// A listener with a control connection ----------------------------------------

/// A listener and a control connection straight to the same server, the
/// backend process ID of the control connection, the listener's own
/// backend identity, two channels that no other test uses, and two
/// subscribers of the test process.
pub type ListenerSession {
  ListenerSession(
    listener: Listener,
    control: Connection,
    control_process_id: Int,
    backend: String,
    channel: String,
    other_channel: String,
    first: Subject(ListenMessage),
    second: Subject(ListenMessage),
  )
}

/// What an act gave, with the listener session that it ran on.
pub type ListenerOutcome(outcome) {
  ListenerOutcome(session: ListenerSession, outcome: outcome)
}

// A listener with one subscription --------------------------------------------

/// A listener with one subscription of `subscriber` on a channel that no
/// other test uses.
pub type SubscribedListener {
  SubscribedListener(
    listener: Listener,
    subscriber: Subject(ListenMessage),
    subscription: Subscription,
  )
}

// A listener behind a gate ----------------------------------------------------

/// A listener to a driver server through a gate proxy (see
/// `listener_gate`), with a first reconnect delay of 10 milliseconds, and
/// two subscribers of the calling process.
pub type GatedListener {
  GatedListener(
    listener: Listener,
    worker: Pid,
    gate: Gate,
    first: Subject(ListenMessage),
    second: Subject(ListenMessage),
  )
}

/// What an act gave, with the gated listener that it ran on.
pub type GatedOutcome(outcome) {
  GatedOutcome(gated: GatedListener, outcome: outcome)
}

// A listener through a proxy, with short timeouts -------------------------------

/// A listener to a driver server through a proxy (see `proxy`), a
/// subscriber of the calling process, and a channel that no other test
/// uses. Each `LISTEN` has 100 milliseconds, and a caller of the
/// connection waits 1.1 seconds more.
pub type ProxiedListener {
  ProxiedListener(
    listener: Listener,
    worker: Pid,
    proxy: Proxy,
    subscriber: Subject(ListenMessage),
    channel: String,
  )
}

// Listeners -------------------------------------------------------------------

/// Use the same bounded delay on every run so gate tests control the retry.
pub fn listener_config(port: Int, first: Int, longest: Int) -> Config {
  config(port)
  |> set_reconnect_delays(first, longest)
  |> set_reconnect_strategy(capped_delay)
  |> set_query_timeout(TimeoutAfter(5000))
}

/// Starts a listener with `config`.
pub fn start_configured_listener(config: Config) -> Result(Listener, String) {
  start_listener(config)
  |> map_error(fn(error) { "could not start a listener: " <> inspect(error) })
}

/// Subscribes `subscriber` to `channel`.
pub fn subscribe_to(
  listener: Listener,
  channel: String,
  subscriber: Subject(ListenMessage),
) -> Result(Subscription, String) {
  listen(listener, channel, subscriber)
  |> map_error(fn(error) {
    "could not subscribe to " <> channel <> ": " <> inspect(error)
  })
}

/// Ends the subscription.
pub fn unsubscribe_from(
  listener: Listener,
  subscription: Subscription,
) -> Result(Nil, String) {
  unlisten(listener, subscription)
  |> map_error(fn(error) { "could not unsubscribe: " <> inspect(error) })
}

/// The next message of the subscriber, or an error after 5 seconds.
pub fn receive_message(
  subscriber: Subject(ListenMessage),
) -> Result(ListenMessage, String) {
  receive(subscriber, 5000)
  |> map_error(fn(_timeout) { "no listener message within 5 seconds" })
}

/// Starts a listener to `server`, with a first reconnect delay of
/// `first_delay` milliseconds, and a control connection. The probe
/// and the channels get a number that no other test uses.
pub fn start_listener_session(
  first_delay: Int,
  server: Server,
) -> Result(ListenerSession, String) {
  let number = to_string(unique_number())
  use listener <- try(
    start_configured_listener(listener_config(server.port, first_delay, 60_000)),
  )
  start_control(server.port)
  |> try(session_of(listener, number, _))
  |> map_error(stop_listener_after_error(listener, _))
}

/// Stops the listener and the control connection. A teardown for
/// `after_each` and for the context setup. A listener that stopped already
/// stays stopped.
pub fn stop_listener_session(session: ListenerSession) -> Result(Nil, String) {
  Ok(stop_session(session))
}

/// The context of a describe whose tests each get a listener session: one
/// session on `server` for the tree, which gives the context its first
/// value. `start_test_listener` gives each test its own.
///
/// ```gleam
/// describe("listener", listener_session_setup(first_driver_server), [
///   after_each(stop_listener_session),
///   before_each(start_test_listener(first_driver_server, 10)),
///   before_each(subscribe_first),
///   it("gives a notification", fn(session: ListenerSession) {
///     {
///       use _sent <- try(send_notification(session.control, session.channel, "hi"))
///       receive_message(session.first)
///     }
///     |> should
///     |> be_ok
///     |> or_fail_with("Expected the notification")
///   }),
/// ])
/// ```
pub fn listener_session_setup(server: Server) -> Context(ListenerSession) {
  setup(
    setup: fn() { start_listener_session(10, server) },
    teardown: stop_listener_session,
  )
}

/// A `before_each` hook that starts a listener session on `server` for the
/// test. The session in the context it gets stays as it is.
pub fn start_test_listener(
  first_delay: Int,
  server: Server,
) -> fn(ListenerSession) -> Result(ListenerSession, String) {
  fn(_tree_session) { start_listener_session(first_delay, server) }
}

/// A hook that subscribes the first subscriber to the session's channel.
pub fn subscribe_first(
  session: ListenerSession,
) -> Result(ListenerSession, String) {
  subscribe_to(session.listener, session.channel, session.first)
  |> replace(session)
}

/// A hook that subscribes the first subscriber to `channel`.
pub fn subscribe_first_to(
  channel: String,
) -> fn(ListenerSession) -> Result(ListenerSession, String) {
  fn(session: ListenerSession) {
    subscribe_to(session.listener, channel, session.first) |> replace(session)
  }
}

/// A hook that subscribes the second subscriber to the session's channel.
pub fn subscribe_second(
  session: ListenerSession,
) -> Result(ListenerSession, String) {
  subscribe_to(session.listener, session.channel, session.second)
  |> replace(session)
}

/// A hook that subscribes the second subscriber to the session's other
/// channel.
pub fn subscribe_second_to_other(
  session: ListenerSession,
) -> Result(ListenerSession, String) {
  subscribe_to(session.listener, session.other_channel, session.second)
  |> replace(session)
}

/// A hook that subscribes the first subscriber to the session's channel
/// and ends that subscription again.
pub fn subscribe_and_unsubscribe_first(
  session: ListenerSession,
) -> Result(ListenerSession, String) {
  subscribe_to(session.listener, session.channel, session.first)
  |> try(unsubscribe_from(session.listener, _))
  |> replace(session)
}

/// A hook that ends the listener's backend from the control connection,
/// and waits until the server has no backend of the listener left.
pub fn end_session_backend(
  session: ListenerSession,
) -> Result(ListenerSession, String) {
  end_listener_backend(session.backend, session.control)
  |> replace(session)
}

/// A hook that waits for the next message of the first subscriber.
pub fn wait_for_first_message(
  session: ListenerSession,
) -> Result(ListenerSession, String) {
  receive_message(session.first) |> replace(session)
}

/// The context of a describe whose tests each check one value of one
/// shared act: the setup starts a listener session on `server` and runs
/// `act` on it once, and the teardown stops the session. Use it when the
/// act waits in real time, so the wait happens once.
pub fn listener_act_setup(
  first_delay: Int,
  server: Server,
  run act: fn(ListenerSession) -> Result(outcome, String),
) -> Context(ListenerOutcome(outcome)) {
  setup(
    setup: fn() {
      start_listener_session(first_delay, server) |> try(run_act(_, act))
    },
    teardown: fn(shared: ListenerOutcome(outcome)) {
      stop_listener_session(shared.session)
    },
  )
}

/// Starts a listener to `server` and subscribes a subscriber of the
/// calling process.
pub fn start_subscribed_listener(
  server: Server,
) -> Result(SubscribedListener, String) {
  let number = to_string(unique_number())
  let subscriber = new_subject()
  use listener <- try(
    start_configured_listener(listener_config(server.port, 10, 60_000)),
  )
  subscribe_to(listener, "svc827_subscribed_" <> number, subscriber)
  |> map(SubscribedListener(listener, subscriber, _))
  |> map_error(stop_listener_after_error(listener, _))
}

/// Stops the listener. A teardown for `after_each` and for the context
/// setup.
pub fn stop_subscribed_listener(
  subscribed: SubscribedListener,
) -> Result(Nil, String) {
  Ok(stop_listener(subscribed.listener))
}

/// The context of a describe whose tests each get a subscribed listener:
/// one for the tree, which gives the context its first value.
/// `start_test_subscribed` gives each test its own.
pub fn subscribed_setup(server: Server) -> Context(SubscribedListener) {
  setup(
    setup: fn() { start_subscribed_listener(server) },
    teardown: stop_subscribed_listener,
  )
}

/// A `before_each` hook that starts a subscribed listener on `server` for
/// the test.
pub fn start_test_subscribed(
  server: Server,
) -> fn(SubscribedListener) -> Result(SubscribedListener, String) {
  fn(_tree_subscribed) { start_subscribed_listener(server) }
}

/// A hook that ends the subscription.
pub fn end_subscription(
  subscribed: SubscribedListener,
) -> Result(SubscribedListener, String) {
  unsubscribe_from(subscribed.listener, subscribed.subscription)
  |> replace(subscribed)
}

/// Starts a gate proxy to `server` and a listener through it.
pub fn start_gated_listener(server: Server) -> Result(GatedListener, String) {
  start_gated_with(server, run: gated_listener_config)
}

/// Stops the listener and the gate proxy.
pub fn stop_gated_listener(gated: GatedListener) -> Result(Nil, String) {
  Ok(stop_listener_and_gate(gated))
}

/// The context of a describe whose tests each check one value of one
/// shared act on a gated listener: the setup starts the gated listener on
/// `server` and runs `act` once, and the teardown stops it.
pub fn gated_act_setup(
  server: Server,
  run act: fn(GatedListener) -> Result(outcome, String),
) -> Context(GatedOutcome(outcome)) {
  setup(
    setup: fn() { start_gated_listener(server) |> try(run_gated_act(_, act)) },
    teardown: fn(shared: GatedOutcome(outcome)) {
      stop_gated_listener(shared.gated)
    },
  )
}

/// The context of `gated_act_setup`, with the short timeouts of
/// `start_proxied_listener`: each `LISTEN` has 100 milliseconds.
pub fn short_gated_act_setup(
  server: Server,
  run act: fn(GatedListener) -> Result(outcome, String),
) -> Context(GatedOutcome(outcome)) {
  setup(
    setup: fn() {
      start_gated_with(server, run: short_listener_config)
      |> try(run_gated_act(_, act))
    },
    teardown: fn(shared: GatedOutcome(outcome)) {
      stop_gated_listener(shared.gated)
    },
  )
}

/// Starts a proxy to `server` and a listener through it.
pub fn start_proxied_listener(
  server: Server,
) -> Result(ProxiedListener, String) {
  use #(port, proxy) <- try(start_proxy(server.port))
  start_observed(short_listener_config(port))
  |> map(fn(pair) {
    ProxiedListener(
      pair.0,
      pair.1,
      proxy,
      new_subject(),
      "svc895_listen_" <> to_string(unique_number()),
    )
  })
  |> map_error(stop_proxy_after_error(proxy, _))
}

/// Stops the listener and the proxy.
pub fn stop_proxied_listener(proxied: ProxiedListener) -> Result(Nil, String) {
  stop_listener(proxied.listener)
  Ok(stop_proxy(proxied.proxy))
}

/// A `before_each` hook that starts a proxied listener on `server` for the
/// test.
pub fn start_test_proxied_listener(
  server: Server,
) -> fn(ProxiedListener) -> Result(ProxiedListener, String) {
  fn(_tree_proxied) { start_proxied_listener(server) }
}

/// The context of a describe whose tests each get a proxied listener: one
/// for the tree, which gives the context its first value.
/// `start_test_proxied_listener` gives each test its own.
pub fn proxied_listener_setup(server: Server) -> Context(ProxiedListener) {
  setup(
    setup: fn() { start_proxied_listener(server) },
    teardown: stop_proxied_listener,
  )
}

/// The bytes of a server that refuses a statement: an ErrorResponse with
/// ERROR, 42501 and `permission denied`, and ReadyForQuery, idle.
pub fn refusal_bytes() -> BitArray {
  let body = <<
    "SERROR":utf8, 0, "VERROR":utf8, 0, "C42501":utf8, 0,
    "Mpermission denied":utf8, 0, 0,
  >>
  <<"E":utf8, { byte_size(body) + 4 }:32, body:bits, "Z", 5:32, "I">>
}

/// The bytes of a server that answers one `LISTEN` with a result and then
/// an error, as no PostgreSQL server does.
pub fn result_then_refusal_bytes() -> BitArray {
  <<"C", 11:32, "LISTEN":utf8, 0, refusal_bytes():bits>>
}

/// Attempt LISTEN while a test-owned worker cannot run.
pub fn listen_while_paused(proxied: ProxiedListener) {
  with_pause(proxied.worker, fn() {
    listen(proxied.listener, proxied.channel, proxied.subscriber)
  })
}

/// Terminate the test-owned worker before authentication completes.
pub fn read_start_exit() {
  use #(port, server) <- try(start_watched_silent_server())
  let config = listener_config(port, 10, 60_000)
  let answers = new_subject()
  let starter =
    spawn_unlinked(fn() {
      trap_exits(True)
      send(answers, start_listener(config))
    })
  use Nil <- try(wait_for_connection(server))
  use Nil <- try(kill_linked_process(starter))
  receive(answers, 5000)
  |> replace_error("no answer of the start")
}

/// Stop a linked worker and collect the Dream Errors result from LISTEN.
pub fn read_worker_loss(server: Server) {
  use proxied <- try(start_proxied_listener(server))
  stop_connection_process(proxied.worker)
  let result = listen(proxied.listener, proxied.channel, proxied.subscriber)
  use Nil <- try(stop_proxied_listener(proxied))
  Ok(result)
}

/// Send a shutdown signal to the test-owned worker and wait for exit.
@external(erlang, "driver_listener_test_ffi", "stop_connection_process")
pub fn stop_connection_process(pid: Pid) -> Nil

// The control connection ------------------------------------------------------

/// A single session keeps the same backend for notifications and queries.
pub fn start_control(port: Int) -> Result(Connection, String) {
  config(port) |> set_pool_size(1) |> start_pool |> map_error(inspect)
}

/// The backend process ID of the connection, as the number that a
/// notification carries.
pub fn backend_process_id(connection: Connection) -> Result(Int, String) {
  use id <- try(query_text("SELECT pg_backend_pid()::text", connection))
  parse(id)
  |> map_error(fn(_nil) { "expected a backend process ID, got " <> id })
}

/// Sends a notification on `channel` from the control connection.
pub fn send_notification(
  channel: String,
  payload: String,
  control: Connection,
) -> Result(Nil, String) {
  query_text(
    "SELECT pg_notify("
      <> literal(channel)
      <> ", "
      <> literal(payload)
      <> ")::text",
    control,
  )
  |> replace(Nil)
}

/// The last statement of the session with the backend identity
/// `backend`.
pub fn listener_statement(
  backend: String,
  control: Connection,
) -> Result(String, String) {
  query_text(
    "SELECT query FROM pg_stat_activity WHERE datname = current_database() AND usename = current_user AND pid::text || '/' || backend_start::text = "
      <> literal(backend),
    control,
  )
}

/// Asks the control connection again and again, without a sleep, until the
/// listener's last statement is `expected`, and gives the last statement.
pub fn wait_for_statement(
  backend: String,
  expected: String,
  control: Connection,
) -> Result(String, String) {
  wait_for_expected_statement(
    backend,
    expected,
    now_milliseconds() + 5000,
    control,
  )
}

/// Ends the listener's backend from the control connection, and waits
/// until the server has no backend of the listener left.
pub fn end_listener_backend(
  backend: String,
  control: Connection,
) -> Result(Nil, String) {
  use _ended <- try(query_text(
    "SELECT bool_and(pg_terminate_backend(pid))::text FROM pg_stat_activity"
      <> " WHERE datname = current_database() AND usename = current_user AND pid::text || '/' || backend_start::text = "
      <> literal(backend),
    control,
  ))
  wait_for_no_backend(backend, now_milliseconds() + 5000, control)
}

fn start_observed(options) {
  observe_worker(fn() { start_configured_listener(options) }, stop_listener)
}

@external(erlang, "driver_listener_test_ffi", "observe_worker")
fn observe_worker(
  start: fn() -> Result(Listener, String),
  stop: fn(Listener) -> Nil,
) -> Result(#(Listener, Pid), String)

@external(erlang, "driver_listener_test_ffi", "with_pause")
fn with_pause(pid: Pid, run: fn() -> a) -> a

fn query_text(sql, control) {
  one(query(sql), single(text), control) |> map_error(inspect)
}

fn session_of(
  listener: Listener,
  number: String,
  control: Connection,
) -> Result(ListenerSession, String) {
  let session = identify_session(listener, number, control)
  session
  |> map_error(fn(error) {
    stop_pool(control)
    error
  })
}

/// Locate only our backend using a unique channel. Keep its PID and
/// start time to distinguish PID reuse during a reconnect.
fn identify_session(listener, number, control) {
  use control_process_id <- try(backend_process_id(control))
  let probe = "svc827_probe_" <> number
  use subscription <- try(subscribe_to(listener, probe, new_subject()))
  let sql =
    "SELECT pid::text || '/' || backend_start::text FROM pg_stat_activity WHERE datname = current_database() AND usename = current_user AND state = 'idle' AND query = "
    <> literal("LISTEN \"" <> probe <> "\"")
  let result = query_text(sql, control)
  use Nil <- try(unsubscribe_from(listener, subscription))
  use backend <- try(result)
  Ok(ListenerSession(
    listener:,
    control:,
    control_process_id:,
    backend:,
    channel: "svc827_channel_" <> number,
    other_channel: "svc827_other_" <> number,
    first: new_subject(),
    second: new_subject(),
  ))
}

fn stop_listener_after_error(listener: Listener, error: String) -> String {
  stop_listener(listener)
  error
}

fn stop_session(session: ListenerSession) -> Nil {
  stop_listener(session.listener)
  stop_pool(session.control)
}

/// The number of `driver_connection_test_ffi`, which no other caller gets.
@external(erlang, "driver_connection_test_ffi", "unique_lock_key")
fn unique_number() -> Int

fn run_act(
  session: ListenerSession,
  act: fn(ListenerSession) -> Result(outcome, String),
) -> Result(ListenerOutcome(outcome), String) {
  act(session)
  |> map(ListenerOutcome(session, _))
  |> map_error(fn(error) {
    stop_session(session)
    error
  })
}

fn gated_listener_config(port: Int) -> Config {
  listener_config(port, 10, 50)
}

fn start_gated_with(
  server: Server,
  run settings: fn(Int) -> Config,
) -> Result(GatedListener, String) {
  use #(port, gate) <- try(start_gate(server.port))
  start_observed(settings(port))
  |> map(fn(pair) {
    GatedListener(pair.0, pair.1, gate, new_subject(), new_subject())
  })
  |> map_error(fn(error) {
    stop_gate(gate)
    error
  })
}

fn stop_listener_and_gate(gated: GatedListener) -> Nil {
  stop_listener(gated.listener)
  stop_gate(gated.gate)
}

fn run_gated_act(
  gated: GatedListener,
  act: fn(GatedListener) -> Result(outcome, String),
) -> Result(GatedOutcome(outcome), String) {
  act(gated)
  |> map(GatedOutcome(gated, _))
  |> map_error(fn(error) {
    stop_listener_and_gate(gated)
    error
  })
}

fn short_listener_config(port: Int) -> Config {
  listener_config(port, 10, 50)
  |> set_setup_timeout(1000)
  |> set_cancel_timeout(100)
  |> set_query_timeout(TimeoutAfter(100))
}

fn stop_proxy_after_error(proxy: Proxy, error: String) -> String {
  stop_proxy(proxy)
  error
}

fn wait_for_expected_statement(
  backend: String,
  expected: String,
  deadline: Int,
  control: Connection,
) -> Result(String, String) {
  let statement = listener_statement(backend, control)
  let reached = statement == Ok(expected)
  let expired = now_milliseconds() > deadline
  handle_statement_wait(
    reached,
    expired,
    statement,
    backend,
    expected,
    deadline,
    control,
  )
}

fn wait_for_no_backend(
  backend: String,
  deadline: Int,
  control: Connection,
) -> Result(Nil, String) {
  let count =
    query_text(
      "SELECT count(*)::text FROM pg_stat_activity WHERE datname = current_database() AND usename = current_user AND pid::text || '/' || backend_start::text = "
        <> literal(backend),
      control,
    )
  let expired = now_milliseconds() > deadline
  handle_backend_wait(count, expired, backend, deadline, control)
}

fn literal(text: String) -> String {
  "'" <> replace_text(text, "'", "''") <> "'"
}

fn handle_statement_wait(
  reached: Bool,
  expired: Bool,
  statement: Result(String, String),
  backend: String,
  expected: String,
  deadline: Int,
  control: Connection,
) {
  case reached, expired {
    True, _ -> statement
    False, True -> statement
    False, False ->
      wait_for_expected_statement(backend, expected, deadline, control)
  }
}

fn handle_backend_wait(
  count: Result(String, String),
  expired: Bool,
  backend: String,
  deadline: Int,
  control: Connection,
) {
  case count, expired {
    Ok("0"), _ -> Ok(Nil)
    Error(error), _ -> Error(error)
    _, True -> Error("the backend of the listener did not end within 5 seconds")
    _, False -> wait_for_no_backend(backend, deadline, control)
  }
}
