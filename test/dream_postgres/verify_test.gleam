//// The boot check `verify` on PostgreSQL 16 to 19: each query is
//// prepared and checked against the live database, and none runs.

import dream_postgres/boot_check.{validate_queries}
import dream_test/context.{setup}
import dream_test/matchers.{be_equal, be_error, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit
import dream_test/unit_context.{before_all, describe, group, it}
import fixtures/boot_checks.{
  add_one, changed_columns, columns, container_columns, find_with_wrong_codec,
  insert_one, missing_columns, queries, read, read_array, read_composite,
  read_multirange, read_range,
}
import fixtures/no_database.{connection}
import fixtures/schema_changes.{check_after_dropping_not_null, check_unchanged}
import fixtures/server_pools.{choose_version, start, stop}
import fixtures/server_versions.{all, group_name}
import gleam/list.{map}
import matchers/describe_each_error.{describe_each_error}
import matchers/leave_rows.{leave_rows}
import matchers/run_on_pool.{run_on_pool}
import matchers/run_on_stopped_pool.{run_on_stopped_pool}
import matchers/run_with_table.{run_with_table}
import matchers/run_with_temporary_table.{run_with_temporary_table}
import snippets/check_models.{check_models}

/// `verify` on each driver server, with one pool for each server.
pub fn tests() -> TestSuite {
  describe(
    "verify on PostgreSQL 16 to 19",
    setup(start, teardown: stop),
    map(all(), fn(version) {
      group(group_name(version), [
        before_all(choose_version(version)),
        it(
          "a module whose table did not change passes the schema check",
          fn(pools) {
            // Act
            let actual_value =
              pools
              |> should
              |> run_on_pool(check_unchanged("schema_unchanged", _))

            // Assert
            actual_value
            |> be_ok()
            |> be_equal(Nil)
            |> or_fail_with("Expected the hash of the module to match")
          },
        ),
        it("a column that lost NOT NULL fails the schema check", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(check_after_dropping_not_null("schema_not_null", _))

          // Assert
          actual_value
          |> be_error()
          |> describe_each_error()
          |> be_equal([
            "failed: app/models/user: the schema of public.schema_not_null changed after the module was generated; generate it again",
          ])
          |> or_fail_with("Expected the module to be named as changed")
        }),
        it("check_models.gleam names a model whose schema changed", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(check_models)

          // Assert
          actual_value
          |> be_error()
          |> describe_each_error()
          |> be_equal([
            "failed: app/models/user: the schema of public.users changed after the module was generated; generate it again",
          ])
          |> or_fail_with("Expected the user model to be named as changed")
        }),
        it("every check passes on a table that fits the queries", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_temporary_table("checked_users", columns, fn(held) {
              validate_queries([queries()], held)
            })

          // Assert
          actual_value
          |> be_ok()
          |> be_equal(Nil)
          |> or_fail_with("Expected every query to fit the table")
        }),
        it("the checks pass on a pool", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(pool) {
              validate_queries([[add_one()], []], pool)
            })

          // Assert
          actual_value
          |> be_ok()
          |> be_equal(Nil)
          |> or_fail_with("Expected the query to fit the server")
        }),
        it("a query that reads an array column passes", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_temporary_table(
              "checked_events",
              container_columns,
              fn(held) { validate_queries([[read_array()]], held) },
            )

          // Assert
          actual_value
          |> be_ok()
          |> be_equal(Nil)
          |> or_fail_with("Expected the array codec to fit the column")
        }),
        it("a query that reads a range column passes", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_temporary_table(
              "checked_events",
              container_columns,
              fn(held) { validate_queries([[read_range()]], held) },
            )

          // Assert
          actual_value
          |> be_ok()
          |> be_equal(Nil)
          |> or_fail_with("Expected the range codec to fit the column")
        }),
        it("a query that reads a multirange column passes", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_temporary_table(
              "checked_events",
              container_columns,
              fn(held) { validate_queries([[read_multirange()]], held) },
            )

          // Assert
          actual_value
          |> be_ok()
          |> be_equal(Nil)
          |> or_fail_with("Expected the multirange codec to fit the column")
        }),
        it("a query that reads a composite value passes", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_temporary_table(
              "checked_events",
              container_columns,
              fn(held) { validate_queries([[read_composite()]], held) },
            )

          // Assert
          actual_value
          |> be_ok()
          |> be_equal(Nil)
          |> or_fail_with("Expected the composite codec to fit the column")
        }),
        it("a changed column type gives the column error", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_temporary_table(
              "checked_users",
              changed_columns,
              fn(held) { validate_queries([[read()]], held) },
            )

          // Assert
          actual_value
          |> be_error()
          |> describe_each_error()
          |> be_equal([
            "failed: user.read: column 3 (nickname) is int4, and the query reads it with the nullable text codec",
          ])
          |> or_fail_with("Expected the changed type of nickname")
        }),
        it("a missing column gives the error of the server", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_temporary_table(
              "checked_users",
              missing_columns,
              fn(held) { validate_queries([[read()]], held) },
            )

          // Assert
          actual_value
          |> be_error()
          |> describe_each_error()
          |> be_equal([
            "failed: user.read: column \"nickname\" does not exist (42703)",
          ])
          |> or_fail_with("Expected the missing column nickname")
        }),
        it("a wrong parameter codec gives the parameter error", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_temporary_table("checked_users", columns, fn(held) {
              validate_queries([[find_with_wrong_codec()]], held)
            })

          // Assert
          actual_value
          |> be_error()
          |> describe_each_error()
          |> be_equal([
            "failed: user.find_by_email: parameter $1 is text, and the query gives it with the int codec",
          ])
          |> or_fail_with("Expected the int codec of the text parameter")
        }),
        it("every failing query is reported, in order", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_temporary_table(
              "checked_users",
              changed_columns,
              fn(held) {
                validate_queries(
                  [
                    queries(),
                    [find_with_wrong_codec()],
                  ],
                  held,
                )
              },
            )

          // Assert
          actual_value
          |> be_error()
          |> describe_each_error()
          |> be_equal([
            "failed: user.read: column 3 (nickname) is int4, and the query reads it with the nullable text codec",
            "failed: user.create: parameter $3 is int4, and the query gives it with the nullable text codec",
            "failed: user.find_by_email: parameter $1 is text, and the query gives it with the int codec",
          ])
          |> or_fail_with("Expected the three failing queries")
        }),
        it("the check of an INSERT inserts no row", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_table("checked_rows", fn(held) {
              validate_queries([[insert_one()]], held)
            })

          // Assert
          actual_value
          |> leave_rows([])
          |> be_ok()
          |> be_equal(Nil)
          |> or_fail_with("Expected the check to pass and to insert no row")
        }),
        it("a stopped pool gives its one error", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_stopped_pool(fn(stopped) {
              validate_queries([[add_one()]], stopped)
            })

          // Assert
          actual_value
          |> be_error()
          |> describe_each_error()
          |> be_equal(["unavailable: the pool is stopped"])
          |> or_fail_with("Expected the stopped pool to be unavailable")
        }),
        it(
          "a stopped pool gives the error that stopped the schema check",
          fn(pools) {
            // Act
            let actual_value =
              pools
              |> should
              |> run_on_stopped_pool(check_models)

            // Assert
            actual_value
            |> be_error()
            |> describe_each_error()
            |> be_equal([
              "unavailable: dream_postgres.schema_fingerprint: the pool is stopped",
            ])
            |> or_fail_with("Expected the error of the stopped pool")
          },
        ),
      ])
    }),
  )
}

/// `verify` on a connection with no database.
pub fn unit_tests() -> TestSuite {
  unit.describe("verify with no database", [
    unit.it("a connection with no database gives NoDatabaseToVerify", fn() {
      // Act
      let actual_value = validate_queries([queries()], connection())

      // Assert
      actual_value
      |> should
      |> be_error()
      |> describe_each_error()
      |> be_equal([
        "failed: the connection has no database to check the queries against",
      ])
      |> or_fail_with("Expected the connection with no database to fail")
    }),
  ])
}
