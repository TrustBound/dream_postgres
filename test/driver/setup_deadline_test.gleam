//// Observe startup, deadlines, the starter's monitors and reconnection
//// through server text sessions and the public pool event stream.

import dream_postgres/config.{
  NoCertificateCheck, TimeoutAfter, TlsRequired, set_checkout_timeout,
  set_connect_timeout, set_query_timeout, set_setup_timeout, tls,
}
import dream_postgres/error.{
  ClosedByServer, ConnectFailed, ConnectTimedOut, ConnectionLost, InvalidConfig,
  InvalidConnectTimeout, InvalidQueryTimeout, InvalidSetupTimeout,
  ListenerInitFailed, ListenerStartFailed, ListenerStartTimedOut,
  SetupProcessExited, SetupTimedOut,
}
import dream_postgres/listener.{
  create_listener_child, create_listener_name, start_listener,
}
import dream_postgres/server_text.{start_connection, stop_connection}
import dream_test/matchers.{be_equal, be_error, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite, group}
import dream_test/unit
import dream_test/unit_context
import driver/fake_server.{start_silent_server}
import driver/reconnect_server.{
  type BadReconnect, type SecondConnection, Silent, Trickle, bad_reconnect_setup,
  kill_linked_process, linked_process, monitor_count, monitored_by_count,
  start_watched_silent_server, wait_for_connection,
}
import driver/servers.{first_driver_server}
import fixtures/protocol_peer.{observe_connection, stalled_login}
import fixtures/server_pools.{config}
import fixtures/start_gate.{
  read_exit_monitors, read_listener_init_failure, read_listener_timeout,
  read_start_loss, read_start_timeout,
}
import gleam/erlang/process.{
  kill, monitor, new_selector, new_subject, receive, select_specific_monitor,
  selector_receive, self, send, spawn_unlinked, trap_exits,
}
import gleam/result.{flatten, map_error, replace_error, try}
import gleam/string.{inspect}
import matchers/have_cause.{have_cause}
import matchers/have_reason.{have_reason}

/// The tests of the setup deadline.
pub fn tests() -> TestSuite {
  group("the setup deadline", [
    deadline_tests(),
    session_time_tests(),
    start_failure_tests(),
    start_tests(),
    start_monitor_tests(),
    transport_tests(),
    reconnect_tests("a reconnect against a silent server", Silent),
    reconnect_tests(
      "a reconnect against a server that sends a byte at a time",
      Trickle(head: <<"S", 1_000_000:32>>, interval_milliseconds: 20),
    ),
  ])
}

fn deadline_tests() -> TestSuite {
  unit.describe("a setup deadline", [
    unit.it("refuses zero setup time before contacting a server", fn() {
      // Arrange
      let settings = config(first_driver_server.port) |> set_setup_timeout(0)
      // Act
      let actual = observe_connection(settings, "")
      // Assert
      actual
      |> should
      |> be_equal(Ok(InvalidConfig(InvalidSetupTimeout(0))))
      |> or_fail_with("Expected zero to be rejected before open")
    }),
    unit.it("starts a real connection when a minute is available", fn() {
      // Arrange
      let settings =
        config(first_driver_server.port) |> set_setup_timeout(60_000)
      // Act
      let actual =
        start_connection(settings, options: "") |> result.map(stop_connection)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Nil))
      |> or_fail_with("Expected startup within a minute")
    }),
    unit.it("refuses a negative setup timeout", fn() {
      // Arrange
      let settings = config(first_driver_server.port) |> set_setup_timeout(-5)
      // Act
      let actual = observe_connection(settings, "")
      // Assert
      actual
      |> should
      |> be_equal(Ok(InvalidConfig(InvalidSetupTimeout(-5))))
      |> or_fail_with("Expected the invalid setting in the error")
    }),
    unit.it("keeps the shorter TLS timeout when setup has time left", fn() {
      // Arrange
      let timeouts = #(100, 60_000)
      // Act
      let actual = tls_deadline(timeouts)
      // Assert
      actual
      |> should
      |> be_equal(Ok(True))
      |> or_fail_with("Expected a connect timeout on the original endpoint")
    }),
    unit.it("bounds a slow login by the shorter setup deadline", fn() {
      // Act
      let actual = stalled_login()
      // Assert
      actual
      |> should
      |> be_equal(Ok(ConnectFailed(SetupTimedOut)))
      |> or_fail_with("Expected an expired setup")
    }),
  ])
}

fn session_time_tests() -> TestSuite {
  unit.describe("standalone session timeouts", [
    unit.it("refuses a negative setup timeout on a listener", fn() {
      // Arrange
      let settings = config(first_driver_server.port) |> set_setup_timeout(-5)
      // Act
      let answer = start_listener(settings)
      // Assert
      answer
      |> should
      |> be_error
      |> have_cause
      |> have_reason
      |> be_equal(InvalidConfig(InvalidSetupTimeout(-5)))
      |> or_fail_with("Expected the invalid setup time before connecting")
    }),
    unit.it("refuses an invalid connect timeout before creating a child", fn() {
      // Arrange
      let settings = config(first_driver_server.port) |> set_connect_timeout(0)
      let name = create_listener_name("deadline_listener")
      // Act
      let answer = create_listener_child(settings, name: name)
      // Assert
      answer
      |> should
      |> be_error
      |> have_cause
      |> have_reason
      |> be_equal(InvalidConfig(InvalidConnectTimeout(0)))
      |> or_fail_with("Expected the invalid connect time before supervision")
    }),
    unit.it("refuses a negative query timeout on a server text session", fn() {
      // Arrange
      let settings =
        config(first_driver_server.port) |> set_query_timeout(TimeoutAfter(-1))
      // Act
      let result = observe_connection(settings, "")
      // Assert
      result
      |> should
      |> be_equal(Ok(InvalidConfig(InvalidQueryTimeout(-1))))
      |> or_fail_with("Expected a typed query timeout setting failure")
    }),
    unit.it("ignores an unused pool checkout deadline", fn() {
      // Arrange
      let settings = config(first_driver_server.port) |> set_checkout_timeout(0)
      // Act
      let result =
        start_connection(settings, options: "") |> result.map(stop_connection)
      // Assert
      result
      |> should
      |> be_equal(Ok(Nil))
      |> or_fail_with("A standalone session never checks out a pool member")
    }),
  ])
}

fn start_failure_tests() -> TestSuite {
  unit.describe("a process that did not start", [
    unit.it("gives SetupTimedOut when the VM did not run it in time", fn() {
      // Act
      let error = read_start_timeout()

      // Assert
      error
      |> should
      |> be_equal(Ok(ConnectFailed(SetupTimedOut)))
      |> or_fail_with("Expected SetupTimedOut")
    }),
    unit.it("cleans up the startup monitor even on an early exit", fn() {
      // Act
      let actual = read_exit_monitors()
      // Assert
      actual
      |> should
      |> be_equal(Ok(#(ConnectFailed(SetupProcessExited), 0)))
      |> or_fail_with("Expected an exit with no leftover monitors")
    }),
    unit.it("gives SetupExited when it exited while it started", fn() {
      // Act
      let error = read_start_loss()

      // Assert
      error
      |> should
      |> be_equal(Ok(ConnectFailed(SetupProcessExited)))
      |> or_fail_with("Expected SetupExited")
    }),
    unit.it("retains the session failure from the listener initializer", fn() {
      // Act
      let actual = read_listener_init_failure()
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(ListenerStartFailed(ListenerInitFailed("the session did not start"))),
      )
      |> or_fail_with("Expected failed listener initialization")
    }),
    unit.it("reports the listener initialization deadline", fn() {
      // Act
      let actual = read_listener_timeout()
      // Assert
      actual
      |> should
      |> be_equal(Ok(ListenerStartFailed(ListenerStartTimedOut)))
      |> or_fail_with("Expected a stalled listener before login")
    }),
  ])
}

fn start_tests() -> TestSuite {
  unit.describe("a start", [
    unit.it("gives SetupExited when the process ends during its open", fn() {
      // Act
      let started = {
        use #(port, server) <- try(start_watched_silent_server())
        let settings = config(port)
        let answers = new_subject()
        let starter =
          spawn_unlinked(fn() {
            trap_exits(True)
            send(answers, observe_connection(settings, ""))
          })
        use Nil <- try(wait_for_connection(server))
        use Nil <- try(kill_linked_process(starter))
        receive(answers, 5000)
        |> replace_error("no answer of the start")
      }

      // Assert
      started
      |> should
      |> be_ok
      |> be_ok
      |> be_equal(ConnectFailed(SetupProcessExited))
      |> or_fail_with("Expected SetupExited")
    }),
  ])
}

fn start_monitor_tests() -> TestSuite {
  unit.describe("the wait of a start", [
    unit.it("leaves no monitor after a start that worked", fn() {
      // Act
      let monitors = {
        let settings = config(first_driver_server.port)
        let answers = new_subject()
        spawn_unlinked(fn() {
          let count = {
            use connection <- try(
              start_connection(settings, options: "") |> map_error(inspect),
            )
            let count = monitor_count(self())
            stop_connection(connection)
            count
          }
          send(answers, count)
        })
        receive(answers, 5000)
        |> replace_error("no count")
        |> flatten
      }

      // Assert
      monitors
      |> should
      |> be_equal(Ok(0))
      |> or_fail_with("Expected no monitor left in the starter")
    }),
    unit.it("leaves no monitor after a start that failed", fn() {
      // Act
      let monitors = {
        use port <- try(start_silent_server())
        let settings = config(port)
        let settings = set_setup_timeout(settings, 100)
        let answers = new_subject()
        spawn_unlinked(fn() { send(answers, count_after_timeout(settings)) })
        receive(answers, 5000)
        |> replace_error("no count")
        |> flatten
      }

      // Assert
      monitors
      |> should
      |> be_equal(Ok(0))
      |> or_fail_with("Expected no monitor left in the starter")
    }),
    unit.it("leaves no monitor on the process after its starter died", fn() {
      // Act
      let monitors = {
        use #(port, server) <- try(start_watched_silent_server())
        let settings = config(port)
        let settings = set_setup_timeout(settings, 300)
        let starter =
          spawn_unlinked(fn() { start_connection(settings, options: "") })
        use Nil <- try(wait_for_connection(server))
        use connection_pid <- try(linked_process(starter))
        let starter_monitor = monitor(starter)
        kill(starter)
        use _down <- try(
          new_selector()
          |> select_specific_monitor(starter_monitor, fn(down) { down })
          |> selector_receive(5000)
          |> replace_error("the starter did not end"),
        )
        monitored_by_count(connection_pid)
      }

      // Assert
      monitors
      |> should
      |> be_equal(Ok(0))
      |> or_fail_with("Expected no monitor left on the connection process")
    }),
  ])
}

fn count_after_timeout(settings) {
  case observe_connection(settings, "") {
    Ok(ConnectFailed(SetupTimedOut)) -> monitor_count(self())
    other ->
      Error(
        "Expected a setup timeout before checking monitors: " <> inspect(other),
      )
  }
}

fn tls_deadline(timeouts) {
  use port <- try(start_silent_server())
  let #(connect, setup) = timeouts
  let settings =
    config(port)
    |> tls(TlsRequired(NoCertificateCheck, False))
    |> set_connect_timeout(connect)
    |> set_setup_timeout(setup)
  use reason <- try(observe_connection(settings, ""))
  case connect < setup {
    True -> Ok(reason == ConnectFailed(ConnectTimedOut("localhost", port)))
    False -> Ok(reason == ConnectFailed(SetupTimedOut))
  }
}

fn transport_tests() -> TestSuite {
  unit.describe("a transport connect", [
    unit.it("reports an expired setup if the TLS answer outlasts setup", fn() {
      // Act
      let result = tls_deadline(#(60_000, 100))
      // Assert
      result
      |> should
      |> be_equal(Ok(True))
      |> or_fail_with("Expected the setup deadline to end the TLS wait")
    }),
    unit.it("preserves the TLS connect timeout before the setup deadline", fn() {
      // Act
      let result = tls_deadline(#(150, 5000))
      // Assert
      result
      |> should
      |> be_equal(Ok(True))
      |> or_fail_with("Expected the earlier transport timeout")
    }),
  ])
}

fn reconnect_tests(name: String, second: SecondConnection) {
  unit_context.describe(name, bad_reconnect_setup(second, 200), [
    unit_context.it(
      "ends the reconnect with SetupTimedOut at the deadline",
      fn(outcome: BadReconnect) {
        // Act
        let actual_value = outcome.events

        // Assert
        actual_value
        |> should
        |> be_equal([
          ConnectionLost(ClosedByServer),
          ConnectFailed(SetupTimedOut),
        ])
        |> or_fail_with("Expected the loss, then SetupTimedOut")
      },
    ),
    unit_context.it(
      "answers the request that waited behind the reconnect",
      fn(outcome: BadReconnect) {
        // Act
        let actual_value = outcome.waiting_answer

        // Assert
        actual_value
        |> should
        |> be_error
        |> be_equal(ConnectFailed(SetupTimedOut))
        |> or_fail_with(
          "Expected the failed checkout to retain the setup reason",
        )
      },
    ),
  ])
}
