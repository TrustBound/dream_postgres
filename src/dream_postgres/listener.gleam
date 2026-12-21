//// A listener for `LISTEN` and `NOTIFY`: one connection of its own that
//// sends the notifications of its channels to the subjects that subscribed.

import dream_errors.{type Error}
import dream_postgres/config.{
  type Config, create_pool_config, validate_session_times,
}
import dream_postgres/error.{type PostgresError}
import dream_postgres/internal/driver/listener.{
  create_from_name, start, start_registry_monitor, stop, subscribe, supervised,
  unsubscribe,
} as driver_listener
import dream_postgres/internal/driver/listener/process_message.{
  type ListenerMessage, type ListenerProcessMessage, ListenerConfig,
}
import dream_postgres/internal/driver/pool/pool_settings.{type PoolConfig}
import dream_postgres/internal/driver/sink.{to}
import dream_postgres/internal/error/failure.{create_queryless_failure}
import dream_postgres/internal/pool/connection_state.{
  type Settings, get_host, get_port, get_query_deadline,
}
import dream_postgres/internal/query/driver_executor.{
  create_listen_failure_reason, create_listener_error_reason,
  create_listener_start_error_reason, create_unsubscribe_error_reason,
}
import gleam/erlang/process.{type Monitor, type Name, type Subject, new_name}
import gleam/option.{None}
import gleam/otp/supervision.{type ChildSpecification, map_data}
import gleam/result.{map, map_error, try}

/// A listener: one connection of its own, outside the pool, that listens
/// for `NOTIFY` on the channels of its subscriptions. The first
/// subscription of a channel sends `LISTEN`, and when the last one ends,
/// the listener sends `UNLISTEN`. After a loss, the listener connects
/// again and listens again on each channel.
///
/// A listener is two processes: a registry that keeps the subscriptions,
/// and a session that owns the connection. A crash of the session of a
/// supervised listener keeps the subscriptions: each subject gets
/// `NotListening`, then `Listening` when the new session listens. A crash
/// of the registry ends every subscription. See `start_listener_monitor`.
pub opaque type Listener {
  Listener(listener: driver_listener.Listener)
}

/// One subscription of a subject to a channel. `unlisten` ends it.
pub opaque type Subscription {
  Subscription(subscription: process_message.Subscription, channel: String)
}

/// The name of a listener that runs under a supervisor. Make it one time
/// when the program starts, with `create_listener_name("notifications")`:
/// each name is an atom.
pub opaque type ListenerName {
  ListenerName(hidden: Name(ListenerProcessMessage))
}

/// What the subject of a subscription gets.
pub type ListenMessage {
  /// A notification on the channel, from the server process with
  /// `process_id`.
  NotificationArrived(channel: String, payload: String, process_id: Int)
  /// The session does not listen on the channel: the connection is not up
  /// yet, or it is lost. `Listening` or `ListenFailed` follows when the
  /// connection is up again. A notification between the two can be lost.
  NotListening
  /// The listener listens on the channel again, after `NotListening`.
  Listening(channel: String)
  /// The `LISTEN` for the channel failed after a reconnect. The listener
  /// tries again after the next reconnect.
  ListenFailed(channel: String, error: Error(PostgresError))
}

/// Gets the channel of a subscription.
///
/// Returns the channel as `listen` was given it.
///
/// ### Log the end of a subscription <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/subscription_stop_line.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/listener.{type Subscription, get_subscription_channel}
///
/// /// A log line for a subscription that ends.
/// pub fn format_stop_line(subscription: Subscription) -> String {
///   "stop listening on " <> get_subscription_channel(subscription)
/// }
/// ```
pub fn get_subscription_channel(subscription: Subscription) -> String {
  subscription.channel
}

/// A new listener name, made from the prefix and a unique number. Each name
/// is an atom, and the Erlang VM never frees an atom, so make it one time
/// when the program starts.
///
/// ### Allocate service names once at startup and build the handles clients keep <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/service_handles.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/listener.{
///   type Listener, create_listener_name, named_listener,
/// }
/// import dream_postgres/pool.{
///   type Connection, create_named_connection, create_pool_name,
/// }
///
/// /// Allocate service names once at startup and build the handles clients keep.
/// pub fn create_handles() -> #(Connection, Listener) {
///   #(
///     create_named_connection(create_pool_name("orders")),
///     named_listener(create_listener_name("changes")),
///   )
/// }
/// ```
pub fn create_listener_name(prefix: String) -> ListenerName {
  new_name(prefix)
  |> ListenerName
}

/// Starts a listener with the server, the login and the TLS of the
/// config, linked to the calling process. It waits until its connection
/// is up: a server that does not answer gives an error. Each `LISTEN` may
/// take the query timeout of the config, with no limit for `NoTimeout`.
/// Invalid session timeouts fail before startup. Pool-only settings do not apply.
///
/// ### Start a listener and listen on a channel <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/listen_for_jobs.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/config.{type Config}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/listener.{
///   type ListenMessage, type Listener, type Subscription, listen, start_listener,
/// }
/// import gleam/erlang/process.{type Subject}
/// import gleam/result.{try}
///
/// /// Starts a listener and subscribes the subject to the channel `jobs`.
/// pub fn listen_for_jobs(
///   config: Config,
///   jobs: Subject(ListenMessage),
/// ) -> Result(#(Listener, Subscription), Error(PostgresError)) {
///   use listener <- try(start_listener(config))
///   use subscription <- try(listen(listener, "jobs", jobs))
///   Ok(#(listener, subscription))
/// }
/// ```
pub fn start_listener(
  config: Config,
) -> Result(Listener, Error(PostgresError)) {
  use Nil <- try(validate_session_times(config))
  use checked <- try(create_pool_config(config, [], None))
  start(ListenerConfig(
    connection: checked.connection,
    deadline: get_query_deadline(checked.attachment),
  ))
  |> map(Listener)
  |> map_error(create_start_failure(_, checked))
}

/// The child specification of a listener under the app's supervisor,
/// under the name. The start does not wait for the server: until the
/// connection is up, each subject gets `NotListening`. After a restart
/// the new listener takes the same name, so a `named_listener` of it
/// keeps working. The config is checked here, so a wrong config is an
/// error before the supervisor starts. `stop_listener` stops it for good.
///
/// ### Start a listener under a supervisor <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/start_listener_supervisor.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/config.{type Config}
/// import dream_postgres/error.{format_error}
/// import dream_postgres/listener.{type ListenerName, create_listener_child}
/// import gleam/otp/actor.{type Started}
/// import gleam/otp/static_supervisor.{type Supervisor, OneForOne, add, new, start}
/// import gleam/result.{map_error, replace_error, try}
///
/// /// Starts the app's supervisor with a listener under the name
/// /// `notifications`.
/// pub fn start_listener_supervisor(
///   config: Config,
///   notifications: ListenerName,
/// ) -> Result(Started(Supervisor), String) {
///   use listener_child <- try(
///     create_listener_child(config, name: notifications)
///     |> map_error(format_error),
///   )
///   new(OneForOne)
///   |> add(listener_child)
///   |> start
///   |> replace_error("the supervisor did not start")
/// }
/// ```
pub fn create_listener_child(
  config: Config,
  name name: ListenerName,
) -> Result(ChildSpecification(Listener), Error(PostgresError)) {
  use Nil <- try(validate_session_times(config))
  use checked <- try(create_pool_config(config, [], None))
  supervised(
    ListenerConfig(
      connection: checked.connection,
      deadline: get_query_deadline(checked.attachment),
    ),
    name.hidden,
  )
  |> map_data(Listener)
  |> Ok
}

/// The listener that runs under the name. It holds only the name, so it
/// stays valid when the supervisor restarts the listener. While no
/// listener runs under the name, `listen` and `unlisten` fail with
/// `ListenerStopped`.
///
/// ### Listen through the name of a listener <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/listen_by_name.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/listener.{
///   type ListenMessage, type ListenerName, type Subscription, listen,
///   named_listener,
/// }
/// import gleam/erlang/process.{type Subject}
///
/// /// Subscribes the subject to `jobs` on the listener that runs under the
/// /// name, as a supervisor starts it.
/// pub fn listen_by_name(
///   notifications: ListenerName,
///   jobs: Subject(ListenMessage),
/// ) -> Result(Subscription, Error(PostgresError)) {
///   listen(named_listener(notifications), "jobs", jobs)
/// }
/// ```
pub fn named_listener(name: ListenerName) -> Listener {
  Listener(create_from_name(name.hidden))
}

/// A monitor of the listener's registry, owned by the calling process.
/// The registry keeps the subscriptions, so when it ends, by a crash or
/// by `stop_listener`, every subscription ends, and the caller gets the
/// `Down` of the monitor. A supervised listener comes back with no
/// subscription: after the `Down`, the app subscribes again through
/// `named_listener`, and monitors again. A crash of the session alone
/// gives no `Down`: the subscriptions stay. No listener that runs is
/// `ListenerStopped`.
///
/// ### Watch for the end of the registry <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/job_events.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/listener.{
///   type ListenMessage, type ListenerName, named_listener, start_listener_monitor,
/// }
/// import gleam/erlang/process.{
///   type Down, type Selector, type Subject, new_selector, select_map,
///   select_specific_monitor,
/// }
/// import gleam/result.{try}
///
/// pub type JobEvent {
///   JobMessage(message: ListenMessage)
///   /// The registry of the listener ended, and every subscription with it.
///   ListenerEnded(down: Down)
/// }
///
/// /// A selector of the messages of `jobs` and of the end of the listener's
/// /// registry.
/// pub fn job_events(
///   notifications: ListenerName,
///   jobs: Subject(ListenMessage),
/// ) -> Result(Selector(JobEvent), Error(PostgresError)) {
///   use monitor <- try(start_listener_monitor(named_listener(notifications)))
///   new_selector()
///   |> select_map(jobs, JobMessage)
///   |> select_specific_monitor(monitor, ListenerEnded)
///   |> Ok
/// }
/// ```
pub fn start_listener_monitor(
  listener: Listener,
) -> Result(Monitor, Error(PostgresError)) {
  start_registry_monitor(listener.listener)
  |> map_error(create_listener_failure)
}

/// Stops the listener and its connection. Its subscribers get no message.
///
/// ### End a subscription and stop the listener <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/stop_listening.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/listener.{
///   type Listener, type Subscription, stop_listener, unlisten,
/// }
/// import gleam/result.{try}
///
/// /// Ends the subscription, then stops the listener.
/// pub fn stop_listening(
///   listener: Listener,
///   subscription: Subscription,
/// ) -> Result(Nil, Error(PostgresError)) {
///   use Nil <- try(unlisten(listener, subscription))
///   stop_listener(listener)
///   Ok(Nil)
/// }
/// ```
pub fn stop_listener(listener: Listener) -> Nil {
  stop(listener.listener)
}

/// Subscribes the subject to the channel. The channel name is exact: `Jobs`
/// and `jobs` are two channels. The subscription ends with `unlisten`, or
/// when the process of the subject ends. A failed delivery to a missing
/// registered name also ends that subscription. Other subscribers remain.
///
/// The result is `Ok` when the session listens on the channel, and also
/// when the connection is not up: then the subject gets `NotListening` at
/// once, and `Listening` when the session listens. A name of more than 63
/// bytes is `ChannelTooLong`, and a subject with no process is
/// `SubscriberHasNoProcess`.
///
/// ### Wait for the next notification <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/next_job.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/listener.{
///   type ListenMessage, ListenFailed, Listening, NotListening, NotificationArrived,
/// }
/// import gleam/erlang/process.{type Subject, receive}
///
/// /// The payload of the next notification, or `Error(Nil)` when none came
/// /// within 5 seconds. It skips the messages about the listening state.
/// pub fn next_job(jobs: Subject(ListenMessage)) -> Result(String, Nil) {
///   case receive(jobs, 5000) {
///     Ok(NotificationArrived(payload:, ..)) -> Ok(payload)
///     Ok(NotListening) | Ok(Listening(..)) | Ok(ListenFailed(..)) ->
///       next_job(jobs)
///     Error(Nil) -> Error(Nil)
///   }
/// }
/// ```
pub fn listen(
  listener: Listener,
  channel: String,
  subject: Subject(ListenMessage),
) -> Result(Subscription, Error(PostgresError)) {
  subscribe(listener.listener, channel, to(subject, listen_message))
  |> map(Subscription(_, channel:))
  |> map_error(create_listener_failure)
}

/// Ends the subscription. When it was the last one of its channel, the
/// listener sends `UNLISTEN`.
///
/// ### End a subscription and stop the listener <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/stop_listening.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/listener.{
///   type Listener, type Subscription, stop_listener, unlisten,
/// }
/// import gleam/result.{try}
///
/// /// Ends the subscription, then stops the listener.
/// pub fn stop_listening(
///   listener: Listener,
///   subscription: Subscription,
/// ) -> Result(Nil, Error(PostgresError)) {
///   use Nil <- try(unlisten(listener, subscription))
///   stop_listener(listener)
///   Ok(Nil)
/// }
/// ```
pub fn unlisten(
  listener: Listener,
  subscription: Subscription,
) -> Result(Nil, Error(PostgresError)) {
  unsubscribe(listener.listener, subscription.subscription)
  |> map_error(create_unsubscribe_failure)
}

/// The listen message of the client for a message of the driver's
/// listener.
fn listen_message(message: ListenerMessage) -> ListenMessage {
  case message {
    process_message.NotificationArrived(notification:) ->
      NotificationArrived(
        channel: notification.channel,
        payload: notification.payload,
        process_id: notification.process_id,
      )
    process_message.NotListening -> NotListening
    process_message.Listening(channel:) -> Listening(channel:)
    process_message.ListenFailed(channel:, error: failure) ->
      ListenFailed(
        channel:,
        error: create_queryless_failure(create_listen_failure_reason(failure)),
      )
  }
}

fn create_start_failure(start_error, checked: PoolConfig(Settings)) {
  create_queryless_failure(create_listener_start_error_reason(
    start_error,
    get_host(checked.attachment),
    get_port(checked.attachment),
  ))
}

fn create_listener_failure(listener_error) {
  create_queryless_failure(create_listener_error_reason(listener_error))
}

fn create_unsubscribe_failure(unsubscribe_error) {
  create_queryless_failure(create_unsubscribe_error_reason(unsubscribe_error))
}
