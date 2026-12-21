//// The query timeout: a query that passes it is cancelled, `NoTimeout`
//// lets a query run until the server answers, and a timeout below 1 ms is
//// refused before anything starts.

import dream_postgres/codec.{int}
import dream_postgres/config.{NoTimeout, TimeoutAfter, set_query_timeout}
import dream_postgres/error.{InvalidConfig, InvalidQueryTimeout, QueryTimeout}
import dream_postgres/listener.{listen}
import dream_postgres/pool.{create_pool_child, create_pool_name, start_pool}
import dream_postgres/query.{one, query, run_sql}
import dream_postgres/row.{single}
import dream_postgres/transaction.{
  commit, create_rollback_failure, step, transaction,
}
import dream_test/matchers.{be_equal, be_error, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import driver/servers.{first_driver_server}
import fixtures/server_pools
import gleam/erlang/process.{new_subject}
import gleam/function.{identity}
import gleam/result.{try}
import matchers/collect_with_listener_of.{collect_with_listener_of}
import matchers/extract_listen_payloads.{extract_listen_payloads}
import matchers/have_cause.{have_cause}
import matchers/have_reason.{have_reason}
import matchers/run_on_started_pool.{run_on_started_pool}

/// The query timeout on the first driver server, and its check at start.
pub fn tests() -> TestSuite {
  describe("the query timeout", [
    on_a_server_tests(),
    refused_timeout_tests(),
  ])
}

fn on_a_server_tests() {
  group("on a server", [
    it("a query that passes its timeout is QueryTimeout", fn() {
      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> set_query_timeout(TimeoutAfter(milliseconds: 200))
        |> should
        |> run_on_started_pool(fn(connection) {
          query("SELECT 1 FROM pg_sleep(0.5)")
          |> one(single(int), connection)
        })

      // Assert
      actual_value
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(QueryTimeout(stopped_on_server: True))
      |> or_fail_with("Expected QueryTimeout after 200 ms")
    }),
    it("a query with no timeout runs past the old limit", fn() {
      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> set_query_timeout(TimeoutAfter(milliseconds: 200))
        |> set_query_timeout(NoTimeout)
        |> should
        |> run_on_started_pool(fn(connection) {
          query("SELECT 1 FROM pg_sleep(0.5)")
          |> one(single(int), connection)
        })

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(1)
      |> or_fail_with("Expected the query to run for 500 ms with no timeout")
    }),
    it("run_sql with no timeout runs past the old limit", fn() {
      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> set_query_timeout(NoTimeout)
        |> should
        |> run_on_started_pool(fn(connection) {
          run_sql("SELECT pg_sleep(0.5)", connection)
        })

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(Nil)
      |> or_fail_with("Expected run_sql to run for 500 ms with no timeout")
    }),
    it("a transaction with no timeout runs a step past the old limit", fn() {
      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> set_query_timeout(NoTimeout)
        |> should
        |> run_on_started_pool(fn(connection) {
          transaction(
            connection,
            database: identity,
            rollback_also_failed: create_rollback_failure,
          )
          |> step(fn(transaction_connection) {
            query("SELECT 1 FROM pg_sleep(0.5)")
            |> one(single(int), transaction_connection)
          })
          |> commit
        })

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(1)
      |> or_fail_with("Expected the step to run for 500 ms with no timeout")
    }),
    it("a listener with no timeout gets a notification", fn() {
      // Arrange
      let messages = new_subject()

      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> set_query_timeout(NoTimeout)
        |> should
        |> collect_with_listener_of(
          messages,
          within: 500,
          work: fn(started_listener, connection) {
            use _subscription <- try(listen(
              started_listener,
              "untimed_jobs",
              messages,
            ))
            run_sql("NOTIFY untimed_jobs, 'hello'", connection)
          },
        )

      // Assert
      actual_value
      |> extract_listen_payloads()
      |> be_equal([#("untimed_jobs", "hello")])
      |> or_fail_with("Expected the notification with no timeout")
    }),
  ])
}

fn refused_timeout_tests() {
  group("a timeout below 1 ms", [
    it("a query timeout of 0 ms is InvalidConfig at start", fn() {
      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> set_query_timeout(TimeoutAfter(milliseconds: 0))
        |> start_pool

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(InvalidConfig(InvalidQueryTimeout(0)))
      |> or_fail_with("Expected InvalidQueryTimeout(0) at start")
    }),
    it("a negative query timeout is InvalidConfig at start", fn() {
      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> set_query_timeout(TimeoutAfter(milliseconds: -5))
        |> start_pool

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(InvalidConfig(InvalidQueryTimeout(-5)))
      |> or_fail_with("Expected InvalidQueryTimeout(-5) at start")
    }),
    it("a query timeout of 0 ms is InvalidConfig at supervised_pool", fn() {
      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> set_query_timeout(TimeoutAfter(milliseconds: 0))
        |> create_pool_child(name: create_pool_name("refused_query_timeout"))

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(InvalidConfig(InvalidQueryTimeout(0)))
      |> or_fail_with("Expected InvalidQueryTimeout(0) at supervised_pool")
    }),
  ])
}
