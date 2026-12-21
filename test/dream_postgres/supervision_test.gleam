//// A pool under the app's supervisor: its child specification, the
//// connection from its name, and the name after a restart.

import dream_postgres/codec.{int}
import dream_postgres/error.{InvalidConfig, InvalidPort, PoolStopped}
import dream_postgres/pool.{
  create_named_connection, create_pool_child, create_pool_name,
  pool_name_to_hidden,
}
import dream_postgres/query.{all, query}
import dream_postgres/row.{single}
import dream_test/matchers.{be_equal, be_error, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/server_pools.{config}
import fixtures/supervisors.{wait_for_restarts}
import gleam/erlang/process.{kill, named}
import gleam/result.{map, map_error, replace_error, try}
import matchers/have_cause.{have_cause}
import matchers/have_reason.{have_reason}
import matchers/run_on_supervised_pool.{run_on_supervised_pool}

pub fn tests() -> TestSuite {
  describe("a pool under a supervisor", [
    it("answers through the connection of its name", fn() {
      // Arrange
      let name = create_pool_name("supervised_pool_answers")

      // Act
      let actual_value =
        config(5441)
        |> should
        |> run_on_supervised_pool(name, fn(_supervisor) {
          all(query("SELECT 1"), single(int), create_named_connection(name))
        })

      // Assert
      actual_value
      |> be_ok()
      |> be_equal([1])
      |> or_fail_with("Expected the named pool to answer SELECT 1")
    }),
    it("answers through the same name after the supervisor restarts it", fn() {
      // Arrange
      let name = create_pool_name("supervised_pool_restarts")

      // Act
      let actual_value =
        config(5441)
        |> should
        |> run_on_supervised_pool(name, fn(supervisor) {
          let first_pool = named(pool_name_to_hidden(name))
          map(first_pool, kill)
          |> map(fn(_killed) { wait_for_restarts(supervisor) })
          |> replace_error(PoolStopped)
          |> try(fn(_restarted) {
            all(query("SELECT 2"), single(int), create_named_connection(name))
            |> map_error(fn(_failure) { PoolStopped })
          })
        })

      // Assert
      actual_value
      |> be_ok()
      |> be_equal([2])
      |> or_fail_with(
        "Expected the restarted pool to answer under the same name",
      )
    }),
    it("refuses a config that cannot start, before any supervisor", fn() {
      // Act
      let actual_value =
        config(70_000)
        |> create_pool_child(name: create_pool_name("supervised_bad_port"))

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(InvalidConfig(InvalidPort(70_000)))
      |> or_fail_with("Expected InvalidConfig(InvalidPort(70000))")
    }),
    it("gives PoolStopped while no pool runs under the name", fn() {
      // Act
      let actual_value =
        all(
          query("SELECT 1"),
          single(int),
          create_named_connection(create_pool_name("no_pool_runs_here")),
        )

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(PoolStopped)
      |> or_fail_with("Expected PoolStopped for a name with no pool")
    }),
  ])
}
