//// The listener of the client: LISTEN and NOTIFY on PostgreSQL 16 to 19,
//// and the mapping of each message and error of the driver's listener.

import dream_postgres/config.{
  TimeoutAfter, set_cancel_timeout, set_query_timeout, set_reconnect_delays,
  set_setup_timeout,
}
import dream_postgres/error.{
  ChannelTooLong, ConnectFailed, ConnectionProcessDown, ConnectionRefused,
  ErrorSeverity, InvalidConfig, InvalidPort, ListenerInitFailed,
  ListenerProcessExited, ListenerStartFailed, ListenerStartTimedOut,
  ListenerStopped, QueryTimeout, RequestNotWritable, Server, ServerError,
  SetupTimedOut, SubscriberHasNoProcess, UnexpectedListenAnswer,
  ZeroByteInString, format_error,
}
import fixtures/reported_errors.{shutdown_error}

import dream_postgres/internal/driver/listener
import dream_postgres/internal/driver/listener/process_message.{
  ListenerConnectionDown,
}

import dream_postgres/listener.{
  ListenFailed, Listening, NotListening, NotificationArrived,
  create_listener_child, create_listener_name, listen, named_listener,
  start_listener, start_listener_monitor, stop_listener, unlisten,
} as _
import dream_postgres/query.{run_sql}
import dream_test/context.{setup}
import dream_test/matchers.{
  be_empty, be_equal, be_error, be_ok, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit
import dream_test/unit_context.{before_all, describe, group, it}
import driver/fake_server.{start_silent_server}
import driver/listener_gate.{
  break_gate, delay_first_query, hold_first_query, open_gate, start_gate,
  stop_gate, wait_refused,
}
import driver/proxy.{answer_next_request, inject, start_proxy, stop_proxy}
import driver/servers.{first_driver_server}
import fixtures/listen_messages.{receive_messages, wait_for_down}
import fixtures/postgres_failure.{without_query}
import fixtures/server_pools.{choose_version, config, start, stop}
import fixtures/server_versions.{all, group_name}
import gleam/bit_array.{byte_size}
import gleam/erlang/process.{Killed, named_subject, new_name, new_subject}
import gleam/list.{append, flatten}
import gleam/otp/actor.{InitExited, InitFailed, InitTimeout}
import gleam/result.{map_error, try}
import matchers/collect_with_listener.{collect_with_listener}
import matchers/extract_listen_payloads.{extract_listen_payloads}
import matchers/have_cause.{have_cause}
import matchers/have_reason.{have_reason}
import matchers/map_listen_failure.{map_listen_failure}
import matchers/map_listener_start_error.{map_listener_start_error}
import matchers/read_subscription_channel.{read_subscription_channel}
import matchers/run_with_listener.{run_with_listener}
import matchers/run_with_supervised_listener.{run_with_supervised_listener}
import snippets/subscription_stop_line.{format_stop_line}

/// A channel name of 64 bytes: one more than PostgreSQL keeps.
const too_long_channel =
  "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"

/// The listener on each driver server, with one pool for each server to
/// send the NOTIFY.
pub fn tests() -> TestSuite {
  describe(
    "the listener on PostgreSQL 16 to 19",
    setup(start, teardown: stop),
    list.map(all(), fn(version) {
      group(group_name(version), [
        before_all(choose_version(version)),
        it("a NOTIFY from a pool connection arrives", fn(pools) {
          // Arrange
          let messages = new_subject()

          // Act
          let actual_value =
            pools
            |> should
            |> collect_with_listener(
              messages,
              within: 500,
              work: fn(listener, connection) {
                use _subscription <- try(listen(
                  listener,
                  "arriving_jobs",
                  messages,
                ))
                run_sql("NOTIFY arriving_jobs, 'hello'", connection)
              },
            )

          // Assert
          actual_value
          |> extract_listen_payloads()
          |> be_equal([#("arriving_jobs", "hello")])
          |> or_fail_with("Expected the notification on jobs")
        }),
        it("unlisten stops the notifications", fn(pools) {
          // Arrange
          let messages = new_subject()

          // Act
          let actual_value =
            pools
            |> should
            |> collect_with_listener(
              messages,
              within: 500,
              work: fn(listener, connection) {
                use subscription <- try(listen(listener, "ended_jobs", messages))
                use Nil <- try(unlisten(listener, subscription))
                run_sql("NOTIFY ended_jobs, 'after the end'", connection)
              },
            )

          // Assert
          actual_value
          |> be_empty()
          |> or_fail_with("Expected no notification after unlisten")
        }),
        it(
          "unlisten before the first login removes a pending subscription",
          fn(pools) {
            // Arrange
            let messages = new_subject()
            let name = create_listener_name("pending_subscriptions")
            let handle = named_listener(name)

            // Act
            let observed =
              pools
              |> should
              |> run_with_supervised_listener(name, fn(gate, connection) {
                use pending <- try(
                  listen(handle, "removed_jobs", messages)
                  |> map_error(format_error),
                )
                use Nil <- try(
                  unlisten(handle, pending) |> map_error(format_error),
                )
                use _active <- try(
                  listen(handle, "active_jobs", messages)
                  |> map_error(format_error),
                )
                open_gate(gate)
                use states <- try(receive_messages(
                  messages,
                  count: 3,
                  within: 5000,
                ))
                use Nil <- try(
                  run_sql(
                    "NOTIFY removed_jobs, 'old'; NOTIFY active_jobs, 'new'",
                    connection,
                  )
                  |> map_error(format_error),
                )
                receive_messages(messages, count: 1, within: 5000)
                |> result.map(append(states, _))
              })

            // Assert
            observed
            |> extract_listen_payloads()
            |> be_equal([
              #("NotListening", ""),
              #("NotListening", ""),
              #("Listening active_jobs", ""),
              #("active_jobs", "new"),
            ])
            |> or_fail_with(
              "Only the channel still registered should be restored",
            )
          },
        ),
        it(
          "a supervised listener answers through its name, after NotListening and Listening",
          fn(pools) {
            // Arrange
            let messages = new_subject()
            let name = create_listener_name("supervised_listener")

            // Act
            let actual_value =
              pools
              |> should
              |> run_with_supervised_listener(name, fn(gate, connection) {
                use _subscription <- try(
                  listen(named_listener(name), "named_jobs", messages)
                  |> map_error(format_error),
                )
                open_gate(gate)
                use states <- try(receive_messages(
                  messages,
                  count: 2,
                  within: 5000,
                ))
                use Nil <- try(
                  run_sql("NOTIFY named_jobs, 'by name'", connection)
                  |> map_error(format_error),
                )
                receive_messages(messages, count: 1, within: 5000)
                |> result.map(append(states, _))
              })

            // Assert
            actual_value
            |> extract_listen_payloads()
            |> be_equal([
              #("NotListening", ""),
              #("Listening named_jobs", ""),
              #("named_jobs", "by name"),
            ])
            |> or_fail_with(
              "Expected NotListening, Listening and the notification through the name",
            )
          },
        ),
        it(
          "after a lost database connection the subject hears NotListening, then Listening, then NOTIFY",
          fn(pools) {
            // Arrange
            let messages = new_subject()
            let name = create_listener_name("crashed_session_listener")

            // Act
            let actual_value =
              pools
              |> should
              |> run_with_supervised_listener(name, fn(gate, connection) {
                use _subscription <- try(
                  listen(named_listener(name), "revived_jobs", messages)
                  |> map_error(format_error),
                )
                open_gate(gate)
                use first_states <- try(receive_messages(
                  messages,
                  count: 2,
                  within: 5000,
                ))
                break_gate(gate)
                wait_refused(gate)
                open_gate(gate)
                use crash_states <- try(receive_messages(
                  messages,
                  count: 2,
                  within: 5000,
                ))
                use Nil <- try(
                  run_sql(
                    "NOTIFY revived_jobs, 'after the disconnect'",
                    connection,
                  )
                  |> map_error(format_error),
                )
                receive_messages(messages, count: 1, within: 5000)
                |> result.map(fn(notified) {
                  flatten([first_states, crash_states, notified])
                })
              })

            // Assert
            actual_value
            |> extract_listen_payloads()
            |> be_equal([
              #("NotListening", ""),
              #("Listening revived_jobs", ""),
              #("NotListening", ""),
              #("Listening revived_jobs", ""),
              #("revived_jobs", "after the disconnect"),
            ])
            |> or_fail_with(
              "Expected NotListening and Listening, again after the disconnect, then the notification",
            )
          },
        ),
        it("the monitor of a listener fires when it stops", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_listener(fn(listener, _connection) {
              use monitor <- try(start_listener_monitor(listener))
              stop_listener(listener)
              Ok(wait_for_down(monitor, within: 5000))
            })

          // Assert
          actual_value
          |> be_ok()
          |> be_ok()
          |> be_equal(Nil)
          |> or_fail_with("Expected the Down of the listener")
        }),
        it("a channel name of 64 bytes is ChannelTooLong", fn(pools) {
          // Arrange
          let messages = new_subject()

          // Act
          let actual_value =
            pools
            |> should
            |> run_with_listener(fn(listener, _connection) {
              listen(listener, too_long_channel, messages)
            })

          // Assert
          actual_value
          |> be_error()
          |> have_cause()
          |> have_reason()
          |> be_equal(ChannelTooLong(too_long_channel))
          |> or_fail_with("Expected ChannelTooLong")
        }),
        it("a subscription gives back the channel it listens on", fn(pools) {
          // Arrange
          let messages = new_subject()

          // Act
          let actual_value =
            pools
            |> should
            |> run_with_listener(fn(listener, _connection) {
              listen(listener, "named_channel_jobs", messages)
            })

          // Assert
          actual_value
          |> be_ok()
          |> read_subscription_channel()
          |> be_equal("named_channel_jobs")
          |> or_fail_with("Expected the channel named_channel_jobs")
        }),
        it("a log line names the channel of a subscription", fn(pools) {
          // Arrange
          let messages = new_subject()

          // Act
          let actual_value =
            pools
            |> should
            |> run_with_listener(fn(listener, _connection) {
              listen(listener, "stopped_jobs", messages)
              |> result.map(format_stop_line)
            })

          // Assert
          actual_value
          |> be_ok()
          |> be_equal("stop listening on stopped_jobs")
          |> or_fail_with("Expected the channel in the log line")
        }),
        it("a subject with no process is SubscriberHasNoProcess", fn(pools) {
          // Arrange
          let nobody = named_subject(new_name("nobody_listens"))

          // Act
          let actual_value =
            pools
            |> should
            |> run_with_listener(fn(listener, _connection) {
              listen(listener, "jobs", nobody)
            })

          // Assert
          actual_value
          |> be_error()
          |> have_cause()
          |> have_reason()
          |> be_equal(SubscriberHasNoProcess)
          |> or_fail_with("Expected SubscriberHasNoProcess")
        }),
        it("unlisten on a stopped listener is ListenerStopped", fn(pools) {
          // Arrange
          let messages = new_subject()

          // Act
          let actual_value =
            pools
            |> should
            |> run_with_listener(fn(listener, _connection) {
              use subscription <- try(listen(listener, "jobs", messages))
              stop_listener(listener)
              unlisten(listener, subscription)
            })

          // Assert
          actual_value
          |> be_error()
          |> have_cause()
          |> have_reason()
          |> be_equal(ListenerStopped)
          |> or_fail_with("Expected ListenerStopped")
        }),
      ])
    }),
  )
}

/// Listener failures, cancellations and unsolicited messages on loopback.
pub fn mapping_tests() -> TestSuite {
  unit.describe("listener messages and failures", [
    unit.group("a start with no server", [
      unit.it("is ConnectFailed", fn() {
        // Nothing listens on port 5449 on localhost.

        // Act
        let actual_value =
          config(5449)
          |> start_listener

        // Assert
        actual_value
        |> should
        |> be_error()
        |> have_cause()
        |> have_reason()
        |> be_equal(ConnectFailed(ConnectionRefused("localhost", 5449)))
        |> or_fail_with("Expected ConnectionRefused")
      }),
    ]),
    unit.group("a listener that does not run", [
      unit.it("gives ListenerStopped to monitor_listener", fn() {
        // Act
        let actual_value =
          named_listener(create_listener_name("no_listener_runs"))
          |> start_listener_monitor

        // Assert
        actual_value
        |> should
        |> be_error()
        |> have_cause()
        |> have_reason()
        |> be_equal(ListenerStopped)
        |> or_fail_with("Expected ListenerStopped")
      }),
      unit.it("refuses a config that cannot start, before any supervisor", fn() {
        // Act
        let actual_value =
          config(70_000)
          |> create_listener_child(name: create_listener_name(
            "supervised_listener_bad_port",
          ))

        // Assert
        actual_value
        |> should
        |> be_error()
        |> have_cause()
        |> have_reason()
        |> be_equal(InvalidConfig(InvalidPort(70_000)))
        |> or_fail_with("Expected InvalidConfig(InvalidPort(70000))")
      }),
    ]),
    listen_message_tests(),
    listen_failure_tests(),
    listener_error_tests(),
    unit.group("unsubscribe errors", [
      unit.it("a listener that is gone is ListenerStopped", fn() {
        // Act
        let actual_value =
          run_listener(first_driver_server.port, unsubscribe_after_stop)

        // Assert
        actual_value
        |> should
        |> be_ok()
        |> be_error()
        |> have_cause()
        |> have_reason()
        |> be_equal(ListenerStopped)
        |> or_fail_with("Expected ListenerStopped")
      }),
    ]),
    listener_start_error_tests(),
  ])
}

fn listen_message_tests() {
  unit.group("listen messages", [
    unit.it("a notification keeps its channel, payload and process", fn() {
      // Act
      let actual_value = with_proxy(read_notification)

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_ok()
      |> be_equal([
        NotificationArrived(channel: "jobs", payload: "hello", process_id: 42),
      ])
      |> or_fail_with("Expected the notification")
    }),
    unit.it("NotListening stays NotListening", fn() {
      // Act
      let actual_value = observe_changes(reopen)

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal([NotListening, Listening("jobs")])
      |> or_fail_with("Expected NotListening")
    }),
    unit.it("Listening keeps its channel", fn() {
      // Act
      let actual_value = observe_changes(reopen)

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal([NotListening, Listening("jobs")])
      |> or_fail_with("Expected Listening(jobs)")
    }),
    unit.it("a failed LISTEN keeps its channel and its reason", fn() {
      // Act
      let actual_value = observe_changes(delay_first_query)

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal([
        NotListening,
        ListenFailed(
          channel: "jobs",
          error: without_query(QueryTimeout(stopped_on_server: True)),
        ),
      ])
      |> or_fail_with("Expected ListenFailed with QueryTimeout")
    }),
  ])
}

fn listen_failure_tests() {
  unit.group("failed LISTENs", [
    unit.it("a refused LISTEN is Server", fn() {
      // Act
      let actual_value = with_proxy(reject_listen)

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(Server(
        ServerError(
          ..shutdown_error(),
          severity: ErrorSeverity,
          localized_severity: "ERROR",
        ),
      ))
      |> or_fail_with("Expected the report as a Server reason")
    }),
    unit.it("an unexpected answer is UnexpectedListenAnswer", fn() {
      // Act
      let actual_value = with_proxy(answer_twice)

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(UnexpectedListenAnswer)
      |> or_fail_with("Expected UnexpectedListenAnswer")
    }),
    unit.it("a passed deadline is QueryTimeout", fn() {
      // Act
      let actual_value = observe_changes(hold_first_query)

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal([
        NotListening,
        ListenFailed(
          channel: "jobs",
          error: without_query(QueryTimeout(stopped_on_server: False)),
        ),
      ])
      |> or_fail_with("Expected QueryTimeout(False)")
    }),
    unit.it("a zero byte in the channel is RequestNotWritable", fn() {
      // Act
      let actual_value =
        run_listener(first_driver_server.port, listen(
          _,
          "jo\u{0}bs",
          new_subject(),
        ))

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(RequestNotWritable(ZeroByteInString("channel name")))
      |> or_fail_with("Expected RequestNotWritable for the channel name")
    }),
    unit.it("a connection process that is gone is ConnectionProcessDown", fn() {
      // Act
      let actual_value =
        ListenerConnectionDown
        |> should
        |> map_listen_failure()

      // Assert
      actual_value
      |> be_equal(ConnectionProcessDown)
      |> or_fail_with("Expected ConnectionProcessDown")
    }),
  ])
}

fn listener_error_tests() {
  unit.group("refused subscribes", [
    unit.it("a long channel name is ChannelTooLong", fn() {
      // Act
      let actual_value =
        run_listener(first_driver_server.port, listen(
          _,
          too_long_channel,
          new_subject(),
        ))

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(ChannelTooLong(too_long_channel))
      |> or_fail_with("Expected ChannelTooLong")
    }),
    unit.it("a subject with no process is SubscriberHasNoProcess", fn() {
      // Act
      let actual_value =
        run_listener(first_driver_server.port, listen(
          _,
          "jobs",
          named_subject(new_name("missing")),
        ))

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(SubscriberHasNoProcess)
      |> or_fail_with("Expected SubscriberHasNoProcess")
    }),
    unit.it("a failed LISTEN gives the reason of its failure", fn() {
      // Act
      let actual_value = with_proxy(answer_twice)

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(UnexpectedListenAnswer)
      |> or_fail_with("Expected UnexpectedListenAnswer")
    }),
    unit.it("a listener that is gone is ListenerStopped", fn() {
      // Act
      let actual_value =
        run_listener(first_driver_server.port, subscribe_after_stop)

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(ListenerStopped)
      |> or_fail_with("Expected ListenerStopped")
    }),
  ])
}

fn listener_start_error_tests() {
  unit.group("listener start errors", [
    unit.it("a failed connect is ConnectFailed", fn() {
      // Act
      let actual_value = {
        use endpoint <- try(start_silent_server())
        Ok(config(endpoint) |> set_setup_timeout(150) |> start_listener)
      }

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(ConnectFailed(SetupTimedOut))
      |> or_fail_with("Expected ConnectFailed(SetupTimedOut)")
    }),
    unit.it("a start that timed out is ListenerStartTimedOut", fn() {
      // Act
      let actual_value =
        listener.ListenerNotStarted(InitTimeout)
        |> should
        |> map_listener_start_error("db", 5432)

      // Assert
      actual_value
      |> be_equal(ListenerStartFailed(ListenerStartTimedOut))
      |> or_fail_with("Expected ListenerStartTimedOut")
    }),
    unit.it("a refused start is ListenerInitFailed", fn() {
      // Act
      let actual_value =
        listener.ListenerNotStarted(InitFailed("no connection"))
        |> should
        |> map_listener_start_error("db", 5432)

      // Assert
      actual_value
      |> be_equal(ListenerStartFailed(ListenerInitFailed("no connection")))
      |> or_fail_with("Expected ListenerInitFailed")
    }),
    unit.it("an exit during the start is ListenerProcessExited", fn() {
      // Act
      let actual_value =
        listener.ListenerNotStarted(InitExited(Killed))
        |> should
        |> map_listener_start_error("db", 5432)

      // Assert
      actual_value
      |> be_equal(ListenerStartFailed(ListenerProcessExited("killed")))
      |> or_fail_with("Expected ListenerProcessExited(killed)")
    }),
  ])
}

fn run_listener(endpoint, work) {
  let settings =
    config(endpoint)
    |> set_query_timeout(TimeoutAfter(250))
    |> set_cancel_timeout(500)
    |> set_reconnect_delays(
      first_delay_milliseconds: 10,
      longest_delay_milliseconds: 50,
    )
  use handle <- try(start_listener(settings) |> map_error(format_error))
  let outcome = work(handle)
  stop_listener(handle)
  Ok(outcome)
}

fn subscribe_after_stop(handle) {
  stop_listener(handle)
  listen(handle, "jobs", new_subject())
}

fn unsubscribe_after_stop(handle) {
  use subscription <- try(listen(handle, "jobs", new_subject()))
  stop_listener(handle)
  unlisten(handle, subscription)
}

fn with_proxy(work) {
  use #(endpoint, proxy) <- try(start_proxy(first_driver_server.port))
  let answer = run_listener(endpoint, work(proxy, _))
  stop_proxy(proxy)
  answer
}

fn read_notification(proxy, handle) {
  let messages = new_subject()
  use _sub <- try(listen(handle, "jobs", messages) |> map_error(format_error))
  let body = <<42:32, "jobs":utf8, 0, "hello":utf8, 0>>
  inject(proxy, <<"A", { byte_size(body) + 4 }:32, body:bits>>)
  receive_messages(messages, count: 1, within: 2000)
}

fn observe_changes(action) {
  use #(endpoint, gate) <- try(start_gate(first_driver_server.port))
  let answer = run_listener(endpoint, read_changes(gate, action, _))
  stop_gate(gate)
  result.flatten(answer)
}

fn read_changes(gate, action, handle) {
  let messages = new_subject()
  use _sub <- try(listen(handle, "jobs", messages) |> map_error(format_error))
  action(gate)
  receive_messages(messages, count: 2, within: 3000)
}

fn reopen(gate) {
  break_gate(gate)
  wait_refused(gate)
  open_gate(gate)
}

fn shutdown_report() {
  let body = <<
    "SERROR":utf8,
    0,
    "VERROR":utf8,
    0,
    "C57P01":utf8,
    0,
    "Mterminating connection due to administrator command":utf8,
    0,
    0,
  >>
  <<"E", { byte_size(body) + 4 }:32, body:bits, "Z", 5:32, "I">>
}

fn reject_listen(proxy, handle) {
  answer_next_request(proxy, shutdown_report())
  listen(handle, "jobs", new_subject())
}

fn answer_twice(proxy, handle) {
  answer_next_request(proxy, <<
    "C",
    11:32,
    "LISTEN":utf8,
    0,
    shutdown_report():bits,
  >>)
  listen(handle, "jobs", new_subject())
}
