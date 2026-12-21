//// The listener of the client: LISTEN and NOTIFY on PostgreSQL 16 to 19,
//// and the mapping of each message and error of the driver's listener.

import dream_postgres/error.{
  ConnectFailed, ConnectionProcessDown, ConnectionRefused, InvalidConfig,
  InvalidPort, ListenerInitFailed, ListenerProcessExited, ListenerStartFailed,
  ListenerStartTimedOut, ListenerStopped, QueryTimeout, RequestNotWritable,
  Server, UnexpectedListenAnswer, ZeroByteInString, format_error,
}
import fixtures/reported_errors.{shutdown_error}

import dream_postgres/internal/driver/connection/event as connection_event
import dream_postgres/internal/driver/connection/outcome.{Notification}
import dream_postgres/internal/driver/listener
import dream_postgres/internal/driver/listener/process_message.{
  ChannelHasZeroByte, ListenAnswerUnexpected, ListenDeadlinePassed,
  ListenRefused, ListenerConnectionDown, ListenerProcessDown, SubscribeFailed,
}
import dream_postgres/internal/driver/message.{Idle}
import dream_postgres/listener.{
  ListenFailed, Listening, NotListening, NotificationArrived,
  create_listener_child, create_listener_name, listen, listener_name_to_hidden,
  named_listener, start_listener, start_listener_monitor, stop_listener,
  unlisten,
} as _
import dream_postgres/query.{run_sql}
import dream_test/context.{setup}
import dream_test/matchers.{
  be_empty, be_equal, be_error, be_ok, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit
import dream_test/unit_context.{before_all, describe, group, it}
import driver/listener_gate.{open_gate}
import driver/server_named_listener.{listener_session_pid}
import fixtures/listen_messages.{receive_messages, wait_for_down}
import fixtures/postgres_failure.{without_query}
import fixtures/server_pools.{choose_version, config, start, stop}
import fixtures/server_reports.{administrator_shutdown}
import fixtures/server_versions.{all, group_name}
import gleam/erlang/process.{Killed, kill, named_subject, new_name, new_subject}
import gleam/list.{append, flatten}
import gleam/otp/actor.{InitExited, InitFailed, InitTimeout}
import gleam/result.{map_error, try}
import matchers/collect_with_listener.{collect_with_listener}
import matchers/extract_listen_payloads.{extract_listen_payloads}
import matchers/have_cause.{have_cause}
import matchers/have_reason.{have_reason}
import matchers/map_listen_failure.{map_listen_failure}
import matchers/map_listen_message.{map_listen_message}
import matchers/map_listener_error.{map_listener_error}
import matchers/map_listener_start_error.{map_listener_start_error}
import matchers/map_unsubscribe_error.{map_unsubscribe_error}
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
          "after a session crash the subject hears NotListening, then Listening, then NOTIFY",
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
                kill(
                  listener_session_pid(
                    listener.create_from_name(listener_name_to_hidden(name)),
                  ),
                )
                use crash_states <- try(receive_messages(
                  messages,
                  count: 2,
                  within: 5000,
                ))
                use Nil <- try(
                  run_sql("NOTIFY revived_jobs, 'after the crash'", connection)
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
              #("revived_jobs", "after the crash"),
            ])
            |> or_fail_with(
              "Expected NotListening and Listening, again after the crash, then the notification",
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
          |> be_equal(error.ChannelTooLong(too_long_channel))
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
          |> be_equal(error.SubscriberHasNoProcess)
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

/// The mapping of each message and error of the driver's listener, with
/// no server.
pub fn mapping_tests() -> TestSuite {
  unit.describe("the listener, with no server", [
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
          listener.ListenerGone
          |> should
          |> map_unsubscribe_error()

        // Assert
        actual_value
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
      let actual_value =
        process_message.NotificationArrived(Notification(
          process_id: 42,
          channel: "jobs",
          payload: "hello",
        ))
        |> should
        |> map_listen_message()

      // Assert
      actual_value
      |> be_equal(NotificationArrived(
        channel: "jobs",
        payload: "hello",
        process_id: 42,
      ))
      |> or_fail_with("Expected the notification")
    }),
    unit.it("NotListening stays NotListening", fn() {
      // Act
      let actual_value =
        process_message.NotListening
        |> should
        |> map_listen_message()

      // Assert
      actual_value
      |> be_equal(NotListening)
      |> or_fail_with("Expected NotListening")
    }),
    unit.it("Listening keeps its channel", fn() {
      // Act
      let actual_value =
        process_message.Listening("jobs")
        |> should
        |> map_listen_message()

      // Assert
      actual_value
      |> be_equal(Listening("jobs"))
      |> or_fail_with("Expected Listening(jobs)")
    }),
    unit.it("a failed LISTEN keeps its channel and its reason", fn() {
      // Act
      let actual_value =
        process_message.ListenFailed("jobs", ListenDeadlinePassed(True))
        |> should
        |> map_listen_message()

      // Assert
      actual_value
      |> be_equal(ListenFailed(
        channel: "jobs",
        error: without_query(QueryTimeout(stopped_on_server: True)),
      ))
      |> or_fail_with("Expected ListenFailed with QueryTimeout")
    }),
  ])
}

fn listen_failure_tests() {
  unit.group("failed LISTENs", [
    unit.it("a refused LISTEN is Server", fn() {
      // Arrange
      let report = administrator_shutdown()

      // Act
      let actual_value =
        ListenRefused(report, Idle)
        |> should
        |> map_listen_failure()

      // Assert
      actual_value
      |> be_equal(Server(shutdown_error()))
      |> or_fail_with("Expected the report as a Server reason")
    }),
    unit.it("an unexpected answer is UnexpectedListenAnswer", fn() {
      // Act
      let actual_value =
        ListenAnswerUnexpected
        |> should
        |> map_listen_failure()

      // Assert
      actual_value
      |> be_equal(UnexpectedListenAnswer)
      |> or_fail_with("Expected UnexpectedListenAnswer")
    }),
    unit.it("a passed deadline is QueryTimeout", fn() {
      // Act
      let actual_value =
        ListenDeadlinePassed(False)
        |> should
        |> map_listen_failure()

      // Assert
      actual_value
      |> be_equal(QueryTimeout(stopped_on_server: False))
      |> or_fail_with("Expected QueryTimeout(False)")
    }),
    unit.it("a zero byte in the channel is RequestNotWritable", fn() {
      // Act
      let actual_value =
        ChannelHasZeroByte
        |> should
        |> map_listen_failure()

      // Assert
      actual_value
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
        process_message.ChannelTooLong(too_long_channel)
        |> should
        |> map_listener_error()

      // Assert
      actual_value
      |> be_equal(error.ChannelTooLong(too_long_channel))
      |> or_fail_with("Expected ChannelTooLong")
    }),
    unit.it("a subject with no process is SubscriberHasNoProcess", fn() {
      // Act
      let actual_value =
        process_message.SubscriberHasNoProcess
        |> should
        |> map_listener_error()

      // Assert
      actual_value
      |> be_equal(error.SubscriberHasNoProcess)
      |> or_fail_with("Expected SubscriberHasNoProcess")
    }),
    unit.it("a failed LISTEN gives the reason of its failure", fn() {
      // Act
      let actual_value =
        SubscribeFailed(ListenAnswerUnexpected)
        |> should
        |> map_listener_error()

      // Assert
      actual_value
      |> be_equal(UnexpectedListenAnswer)
      |> or_fail_with("Expected UnexpectedListenAnswer")
    }),
    unit.it("a listener that is gone is ListenerStopped", fn() {
      // Act
      let actual_value =
        ListenerProcessDown
        |> should
        |> map_listener_error()

      // Assert
      actual_value
      |> be_equal(ListenerStopped)
      |> or_fail_with("Expected ListenerStopped")
    }),
  ])
}

fn listener_start_error_tests() {
  unit.group("listener start errors", [
    unit.it("a failed connect is ConnectFailed", fn() {
      // Act
      let actual_value =
        listener.ConnectFailed(connection_event.SetupTimedOut)
        |> should
        |> map_listener_start_error("db", 5432)

      // Assert
      actual_value
      |> be_equal(ConnectFailed(error.SetupTimedOut))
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
