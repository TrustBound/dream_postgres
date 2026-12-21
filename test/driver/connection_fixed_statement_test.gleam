//// Proves the errors of `load_built_in_types` and `check_connection_works`
//// on a proxied connection to the first driver server. The proxy answers
//// in place of the server, as no PostgreSQL server answers a fixed
//// statement, or breaks the connection.

import dream_postgres/internal/driver/connection/event.{
  ConnectionLost, SocketFailed,
}
import dream_postgres/internal/driver/connection/extended_query.{
  load_built_in_types,
}
import dream_postgres/internal/driver/connection/request_failure.{
  ConnectionEnded, FixedStatementAnswerUnexpected, FixedStatementFailed,
}
import dream_postgres/internal/driver/connection/simple_query.{
  validate_connection_health,
}
import dream_postgres/internal/driver/deadline.{Within}
import dream_postgres/internal/driver/transport.{SocketClosed}
import dream_test/matchers.{be_equal, be_error, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit_context.{
  type ContextNode, after_each, before_each, describe, group, it,
}
import driver/proxy.{answer_next_request, close_client, freeze, next_kept}
import driver/server_connection.{
  type ProxiedConnection, break_session, caller_answer, proxied_setup,
  start_caller, start_test_proxied, stop_proxied,
}
import driver/server_listener.{result_then_refusal_bytes}
import driver/servers.{first_driver_server}
import gleam/result.{try}

/// The tests of the fixed statements of a connection.
pub fn tests() -> TestSuite {
  describe(
    "the fixed statements of a proxied connection",
    proxied_setup(60_000, first_driver_server),
    [
      after_each(stop_proxied),
      before_each(start_test_proxied(60_000, first_driver_server)),
      it(
        "gives FixedStatementAnswerUnexpected when a fixed statement run gets a COPY",
        fn(proxied: ProxiedConnection) {
          // Arrange
          answer_next_request(proxied.proxy, <<
            "1", 4:32, "2", 4:32, "n", 4:32, "H", 7:32, 0, 0:16, "c", 4:32, "C",
            11:32, "COPY 0":utf8, 0, "Z", 5:32, "I",
          >>)

          // Act
          let answer = load_built_in_types(Within(5000), proxied.connection)

          // Assert
          answer
          |> should
          |> be_error
          |> be_equal(FixedStatementAnswerUnexpected)
          |> or_fail_with("Expected FixedStatementAnswerUnexpected")
        },
      ),
      it(
        "gives FixedStatementAnswerUnexpected when a fixed statement simple query gets two answers",
        fn(proxied: ProxiedConnection) {
          // Arrange
          answer_next_request(proxied.proxy, result_then_refusal_bytes())

          // Act
          let answer =
            validate_connection_health(Within(5000), proxied.connection)

          // Assert
          answer
          |> should
          |> be_error
          |> be_equal(FixedStatementAnswerUnexpected)
          |> or_fail_with("Expected FixedStatementAnswerUnexpected")
        },
      ),
      it(
        "fails a running fixed statement run when the network closes",
        fn(proxied: ProxiedConnection) {
          // Act
          let answer = {
            let kept = freeze(proxied.proxy)
            let running =
              start_caller(fn() {
                load_built_in_types(Within(5000), proxied.connection)
              })
            use _run <- try(next_kept(kept))
            close_client(proxied.proxy)
            caller_answer(running)
          }

          // Assert
          answer
          |> should
          |> be_ok
          |> be_error
          |> be_equal(
            FixedStatementFailed(
              ConnectionEnded(ConnectionLost(SocketFailed(SocketClosed))),
            ),
          )
          |> or_fail_with(
            "Expected the loss for the running fixed statement run",
          )
        },
      ),
      lost_session_tests(),
    ],
  )
}

fn lost_session_tests() -> ContextNode(ProxiedConnection) {
  group("after the network closed", [
    before_each(break_session(close_client)),
    it(
      "fails a fixed statement simple query while the connection is lost",
      fn(proxied: ProxiedConnection) {
        // Act
        let answer =
          validate_connection_health(Within(5000), proxied.connection)

        // Assert
        answer
        |> should
        |> be_error
        |> be_equal(
          FixedStatementFailed(
            ConnectionEnded(ConnectionLost(SocketFailed(SocketClosed))),
          ),
        )
        |> or_fail_with("Expected the error of the loss")
      },
    ),
  ])
}
