//// The public client on PostgreSQL 16 to 19: the config, the pool
//// runners, `with_connection`, `run_sql` and transactions.
////
//// Each server has one pool for all of its tests. A test that writes rows
//// holds one connection with `with_connection` and makes its own
//// temporary table on it, so no table stays on the server.

import dream_errors.{Invalid, NotFound, Unavailable, map_cause}
import dream_postgres/codec.{int, text}
import dream_postgres/config
import dream_postgres/error.{
  InterceptorFailed, NoRows, PostgresError, ServerError, SqlStatementFailed,
  get_server_error,
}

import dream_postgres/pool.{
  add_connection_interceptor, run_with_connection, start_pool, stop_pool,
}
import dream_postgres/query.{
  affected, all, load_optional_row, named, one, parameter, query, run_sql,
}
import dream_postgres/raw.{CommandResult}
import dream_postgres/recording.{
  RecordedEntry, RecordedSql, RecordedSqlFailure, Recording,
}
import dream_postgres/row.{column, get_column_at, get_column_named, row, single}
import dream_postgres/sql_state.{DivisionByZero}
import dream_postgres/transaction.{
  ReadCommitted, RepeatableRead, Serializable, add_dependent_step, check, commit,
  create_rollback_failure, isolation, run_transaction, set_read_only, step,
  transaction,
}
import dream_test/context.{setup}
import dream_test/matchers.{
  be_equal, be_error, be_none, be_ok, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit
import dream_test/unit_context.{before_all, describe, group, it}
import fixtures/client_statements.{divide_by_zero, ids, insert, setting}
import fixtures/interceptors.{refuse_rollback}
import fixtures/no_database.{start_playback}
import fixtures/reported_errors.{division_error}
import fixtures/server_pools.{choose_version, start, stop}
import fixtures/server_versions.{group_name}
import fixtures/transfer_error.{
  DatabaseFailed, NotEnough, RollbackFailed, require_more_than,
}
import gleam/bool.{lazy_guard}
import gleam/function.{identity}
import gleam/list.{repeat}
import gleam/option.{None, Some}
import gleam/result.{flatten, lazy_or, map_error, replace, try}
import matchers/be_database_failed.{be_database_failed}
import matchers/have_kind_name.{have_kind_name}
import matchers/leave_rows.{leave_rows}
import matchers/run_on_pool.{run_on_pool}
import matchers/run_on_started_pool.{run_on_started_pool}
import matchers/run_on_stopped_pool.{run_on_stopped_pool}
import matchers/run_with_table.{run_with_table}
import matchers/summarise_error.{summarise_error}
import matchers/summarise_errors.{summarise_errors}

/// The client on each driver server, with one pool for each server.
pub fn tests() -> TestSuite {
  describe(
    "the client on PostgreSQL 16 to 19",
    setup(start, teardown: stop),
    list.map(server_versions.all(), fn(version) {
      group(group_name(version), [
        before_all(choose_version(version)),
        it("all reads every row on a pool", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              query("SELECT generate_series(1, $1)")
              |> parameter(int, 3)
              |> all(single(int), connection)
            })

          // Assert
          actual_value
          |> be_ok()
          |> be_equal([1, 2, 3])
          |> or_fail_with("Expected the rows 1, 2 and 3")
        }),
        it("one reads a row of two columns on a pool", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              query("SELECT 7, 'seven'::text")
              |> named("seven")
              |> one(
                {
                  use number <- column(int)
                  use name <- column(text)
                  row(#(number, name))
                },
                connection,
              )
            })

          // Assert
          actual_value
          |> be_ok()
          |> be_equal(#(7, "seven"))
          |> or_fail_with("Expected the row 7 and seven")
        }),
        it("column_at and column_named read some of the columns", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              query("SELECT 1 AS first, 'two'::text AS second, 3 AS third")
              |> one(
                {
                  use third <- get_column_at(3, int)
                  use second <- get_column_named("second", text)
                  row(#(third, second))
                },
                connection,
              )
            })

          // Assert
          actual_value
          |> be_ok()
          |> be_equal(#(3, "two"))
          |> or_fail_with("Expected the third column 3 and the second two")
        }),
        it("maybe_one gives None for no row on a pool", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              query("SELECT 1 WHERE false")
              |> load_optional_row(single(int), connection)
            })

          // Assert
          actual_value
          |> be_ok()
          |> be_none()
          |> or_fail_with("Expected None for a query with no row")
        }),
        it(
          "reports a query that finds no row as missing, with the query as the cause",
          fn(pools) {
            // Act
            let actual_value =
              pools
              |> should
              |> run_on_pool(fn(connection) {
                query("SELECT 1 WHERE false")
                |> named("user.find")
                |> one(single(int), connection)
              })

            // Assert
            actual_value
            |> be_error()
            |> be_equal(NotFound(
              "user.find: the query returned no row",
              PostgresError(
                query_name: Some("user.find"),
                sql: Some("SELECT 1 WHERE false"),
                reason: NoRows,
              ),
            ))
            |> or_fail_with(
              "Expected a missing thing with the query as its cause",
            )
          },
        ),
        it("affected gives the row count of the tag on a pool", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              query("SELECT generate_series(1, 4)") |> affected(connection)
            })

          // Assert
          actual_value
          |> be_ok()
          |> be_equal(4)
          |> or_fail_with("Expected the row count 4 of the tag SELECT 4")
        }),
        it("a query that the server refuses gives its error", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(divide_by_zero)

          // Assert
          actual_value
          |> be_error()
          |> summarise_error()
          |> be_equal("invalid 22012")
          |> or_fail_with("Expected the division by zero as invalid 22012")
        }),
        it("with_connection runs each call on one connection", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_table("held_rows", fn(held) {
              use _inserted <- try(insert("held_rows", 1, held))
              // A nested with_connection gets the same connection.
              use inner <- try(
                run_with_connection(held, run: fn(inner) {
                  ids("held_rows", inner)
                })
                |> flatten,
              )
              stop_pool(held)
              Ok(inner)
            })

          // Assert
          actual_value
          |> leave_rows([1])
          |> be_ok()
          |> be_equal([1])
          |> or_fail_with("Expected the nested call to read the inserted row")
        }),
        it("run_sql runs several statements", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              run_sql("SELECT 1; SELECT 2", connection)
            })

          // Assert
          actual_value
          |> be_ok()
          |> be_equal(Nil)
          |> or_fail_with(
            "Expected both statements of the `run_sql` call to run",
          )
        }),
        it("run_sql gives the error of a failed statement", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              run_sql("SELECT 1; SELECT 1 / 0", connection)
            })

          // Assert
          actual_value
          |> be_error()
          |> summarise_error()
          |> be_equal("invalid SqlStatementFailed 1 22012")
          |> or_fail_with(
            "Expected the division by zero of the `run_sql` call after 1 statement",
          )
        }),
        it("run_sql rolls back every statement when one fails", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              run_with_connection(connection, run: fn(held) {
                #(
                  run_sql(
                    "CREATE TEMPORARY TABLE run_sql_rolled_back (id int4); SELECT 1 / 0",
                    held,
                  )
                    |> map_error(get_server_error)
                    |> map_error(option.map(_, fn(report) { report.sql_state })),
                  query(
                    "SELECT to_regclass('pg_temp.run_sql_rolled_back') IS NULL",
                  )
                    |> one(single(codec.bool), held),
                )
              })
            })

          // Assert
          actual_value
          |> be_ok()
          |> be_equal(#(Error(Some(DivisionByZero)), Ok(True)))
          |> or_fail_with("Expected the failed call to leave no table behind")
        }),
        it("every call on a stopped pool is Unavailable", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_stopped_pool(fn(connection) {
              [
                query("SELECT 1")
                  |> all(single(int), connection)
                  |> replace(Nil),
                run_sql("SELECT 1", connection),
                run_with_connection(connection, run: fn(_held) { Nil }),
                transaction(
                  connection,
                  database: identity,
                  rollback_also_failed: create_rollback_failure,
                )
                  |> step(divide_by_zero)
                  |> commit
                  |> replace(Nil),
                {
                  use _transaction_connection <- run_transaction(transaction(
                    connection,
                    database: identity,
                    rollback_also_failed: create_rollback_failure,
                  ))
                  Ok(Nil)
                },
                transaction(
                  connection,
                  database: identity,
                  rollback_also_failed: create_rollback_failure,
                )
                  |> step(divide_by_zero)
                  |> commit
                  |> replace(Nil),
              ]
            })

          // Assert
          actual_value
          |> summarise_errors()
          |> be_equal(repeat("unavailable PoolStopped", 6))
          |> or_fail_with("Expected each of the six calls to be unavailable")
        }),
        it("commit keeps the work of every step", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_table("committed_rows", fn(held) {
              transaction(
                held,
                database: identity,
                rollback_also_failed: create_rollback_failure,
              )
              |> step(insert("committed_rows", 1, _))
              |> step(insert("committed_rows", 2, _))
              |> commit
            })

          // Assert
          actual_value
          |> leave_rows([1, 2])
          |> be_ok()
          |> be_equal(1)
          |> or_fail_with("Expected both rows kept after the commit")
        }),
        it("commit on a pool commits on one held connection", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              transaction(
                connection,
                database: identity,
                rollback_also_failed: create_rollback_failure,
              )
              |> step(fn(transaction_connection) {
                run_sql(
                  "CREATE TEMPORARY TABLE pooled_rows (id int4) ON COMMIT DROP",
                  transaction_connection,
                )
              })
              |> step(insert("pooled_rows", 5, _))
              |> step(ids("pooled_rows", _))
              |> commit
            })

          // Assert
          actual_value
          |> be_ok()
          |> be_equal([5])
          |> or_fail_with("Expected each step to see the table of the first")
        }),
        it("a step error rolls every step back", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_table("step_error_rows", fn(held) {
              transaction(
                held,
                database: DatabaseFailed,
                rollback_also_failed: RollbackFailed,
              )
              |> step(insert("step_error_rows", 1, _))
              |> step(divide_by_zero)
              |> step(insert("step_error_rows", 2, _))
              |> commit
            })

          // Assert
          actual_value
          |> leave_rows([])
          |> be_error()
          |> be_database_failed()
          |> summarise_error()
          |> be_equal("invalid 22012")
          |> or_fail_with("Expected the division by zero and no row kept")
        }),
        it("a check error rolls every step back", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_table("check_error_rows", fn(held) {
              transaction(
                held,
                database: DatabaseFailed,
                rollback_also_failed: RollbackFailed,
              )
              |> step(insert("check_error_rows", 1, _))
              |> check(require_more_than(_, 1))
              |> step(insert("check_error_rows", 2, _))
              |> commit
            })

          // Assert
          actual_value
          |> leave_rows([])
          |> be_error()
          |> be_equal(Invalid("too few rows", NotEnough(found: 1)))
          |> or_fail_with("Expected NotEnough 1 and no row kept")
        }),
        it("a check that passes gives its value to the next step", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              transaction(
                connection,
                database: DatabaseFailed,
                rollback_also_failed: RollbackFailed,
              )
              |> step(fn(transaction_connection) {
                query("SELECT 5")
                |> one(single(int), transaction_connection)
              })
              |> check(require_more_than(_, 1))
              |> add_dependent_step(fn(found, transaction_connection) {
                query("SELECT $1 * 10")
                |> parameter(int, found)
                |> one(single(int), transaction_connection)
              })
              |> commit
            })

          // Assert
          actual_value
          |> be_ok()
          |> be_equal(50)
          |> or_fail_with("Expected 5 to pass the check and give 50")
        }),
        it("step_with gives the value of the step before it", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_table("step_with_rows", fn(held) {
              transaction(
                held,
                database: identity,
                rollback_also_failed: create_rollback_failure,
              )
              |> step(fn(transaction_connection) {
                query("SELECT 4")
                |> one(single(int), transaction_connection)
              })
              |> add_dependent_step(fn(id, transaction_connection) {
                insert("step_with_rows", id * 2, transaction_connection)
              })
              |> commit
            })

          // Assert
          actual_value
          |> leave_rows([8])
          |> be_ok()
          |> be_equal(1)
          |> or_fail_with("Expected the row 8 from the value 4")
        }),
        it("each isolation level is the level of the transaction", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              list.map([ReadCommitted, RepeatableRead, Serializable], fn(level) {
                transaction(
                  connection,
                  database: identity,
                  rollback_also_failed: create_rollback_failure,
                )
                |> isolation(level)
                |> step(setting("transaction_isolation", _))
                |> commit
              })
            })

          // Assert
          actual_value
          |> be_equal([
            Ok("read committed"),
            Ok("repeatable read"),
            Ok("serializable"),
          ])
          |> or_fail_with("Expected each level as the transaction isolation")
        }),
        it("read_only with an isolation level sets both", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              transaction(
                connection,
                database: identity,
                rollback_also_failed: create_rollback_failure,
              )
              |> isolation(RepeatableRead)
              |> set_read_only
              |> step(setting("transaction_isolation", _))
              |> add_dependent_step(fn(level, transaction_connection) {
                setting("transaction_read_only", transaction_connection)
                |> result.map(fn(read_only_setting) {
                  #(level, read_only_setting)
                })
              })
              |> commit
            })

          // Assert
          actual_value
          |> be_ok()
          |> be_equal(#("repeatable read", "on"))
          |> or_fail_with("Expected repeatable read and read only on")
        }),
        it("a write in a read only transaction fails", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              transaction(
                connection,
                database: identity,
                rollback_also_failed: create_rollback_failure,
              )
              |> set_read_only
              |> step(run_sql(
                "CREATE TEMPORARY TABLE read_only_rows (id int4)",
                _,
              ))
              |> commit
            })

          // Assert
          actual_value
          |> be_error()
          |> summarise_error()
          |> be_equal("failed 25006")
          |> or_fail_with("Expected the write to fail with SQLSTATE 25006")
        }),
        it(
          "a swallowed statement error makes commit CommitRolledBack",
          fn(pools) {
            // Act
            let actual_value =
              pools
              |> should
              |> run_with_table("swallowed_rows", fn(held) {
                transaction(
                  held,
                  database: identity,
                  rollback_also_failed: create_rollback_failure,
                )
                |> step(insert("swallowed_rows", 1, _))
                |> step(fn(transaction_connection) {
                  divide_by_zero(transaction_connection)
                  |> lazy_or(fn() { Ok(0) })
                })
                |> commit
              })

            // Assert
            actual_value
            |> leave_rows([])
            |> be_error()
            |> summarise_error()
            |> be_equal("failed CommitRolledBack 22012")
            |> or_fail_with("Expected the commit to roll back, and no row kept")
          },
        ),
        it("a serialization failure (40001) is Retry", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              transaction(
                connection,
                database: DatabaseFailed,
                rollback_also_failed: RollbackFailed,
              )
              |> isolation(Serializable)
              |> step(run_sql(
                "DO $$ BEGIN RAISE EXCEPTION 'conflict' USING ERRCODE = 'serialization_failure'; END $$",
                _,
              ))
              |> commit
            })

          // Assert
          actual_value
          |> be_error()
          |> be_database_failed()
          |> summarise_error()
          |> be_equal("retry 40001")
          |> or_fail_with("Expected the serialization failure as retry 40001")
        }),
        it("run commits the branch that the callback takes", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_table("branch_rows", fn(held) {
              use transaction_connection <- run_transaction(transaction(
                held,
                database: identity,
                rollback_also_failed: create_rollback_failure,
              ))
              use found <- try(
                query("SELECT 2")
                |> one(single(int), transaction_connection),
              )
              use <- lazy_guard(when: found <= 1, return: fn() {
                insert("branch_rows", 0, transaction_connection)
              })
              insert("branch_rows", found, transaction_connection)
            })

          // Assert
          actual_value
          |> leave_rows([2])
          |> be_ok()
          |> be_equal(1)
          |> or_fail_with("Expected the branch for 2 to insert and commit 2")
        }),
        it("run rolls back when the callback gives an error", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_table("run_error_rows", fn(held) {
              use transaction_connection <- run_transaction(transaction(
                held,
                database: DatabaseFailed,
                rollback_also_failed: RollbackFailed,
              ))
              use _inserted <- try(
                insert("run_error_rows", 1, transaction_connection)
                |> map_error(map_cause(_, DatabaseFailed)),
              )
              Error(Invalid("too few rows", NotEnough(found: 1)))
            })

          // Assert
          actual_value
          |> leave_rows([])
          |> be_error()
          |> be_equal(Invalid("too few rows", NotEnough(found: 1)))
          |> or_fail_with("Expected NotEnough 1 and no row kept")
        }),
        it("a failed nested transaction undoes only its own work", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_table("nested_failed_rows", fn(held) {
              transaction(
                held,
                database: identity,
                rollback_also_failed: create_rollback_failure,
              )
              |> step(insert("nested_failed_rows", 1, _))
              |> step(fn(transaction_connection) {
                transaction(
                  transaction_connection,
                  database: identity,
                  rollback_also_failed: create_rollback_failure,
                )
                |> step(insert("nested_failed_rows", 2, _))
                |> step(divide_by_zero)
                |> commit
                |> Ok
              })
              |> add_dependent_step(fn(inner, transaction_connection) {
                insert("nested_failed_rows", 3, transaction_connection)
                |> replace(inner)
              })
              |> commit
            })

          // Assert
          actual_value
          |> leave_rows([1, 3])
          |> be_ok()
          |> be_error()
          |> summarise_error()
          |> be_equal("invalid 22012")
          |> or_fail_with("Expected the inner error, and the rows 1 and 3 kept")
        }),
        it(
          "a nested transaction that succeeds keeps its work, also two deep",
          fn(pools) {
            // Act
            let actual_value =
              pools
              |> should
              |> run_with_table("nested_kept_rows", fn(held) {
                transaction(
                  held,
                  database: identity,
                  rollback_also_failed: create_rollback_failure,
                )
                |> step(insert("nested_kept_rows", 1, _))
                |> step(fn(transaction_connection) {
                  transaction(
                    transaction_connection,
                    database: identity,
                    rollback_also_failed: create_rollback_failure,
                  )
                  |> step(insert("nested_kept_rows", 2, _))
                  |> step(fn(inner_connection) {
                    transaction(
                      inner_connection,
                      database: identity,
                      rollback_also_failed: create_rollback_failure,
                    )
                    |> step(insert("nested_kept_rows", 3, _))
                    |> commit
                  })
                  |> commit
                })
                |> commit
              })

            // Assert
            actual_value
            |> leave_rows([1, 2, 3])
            |> be_ok()
            |> be_equal(1)
            |> or_fail_with("Expected the rows 1, 2 and 3 kept")
          },
        ),
        it(
          "a swallowed error in a nested transaction rolls back only its savepoint",
          fn(pools) {
            // Act
            let actual_value =
              pools
              |> should
              |> run_with_table("nested_swallowed_rows", fn(held) {
                transaction(
                  held,
                  database: identity,
                  rollback_also_failed: create_rollback_failure,
                )
                |> step(insert("nested_swallowed_rows", 1, _))
                |> step(fn(transaction_connection) {
                  transaction(
                    transaction_connection,
                    database: identity,
                    rollback_also_failed: create_rollback_failure,
                  )
                  |> step(insert("nested_swallowed_rows", 2, _))
                  |> step(fn(inner_connection) {
                    divide_by_zero(inner_connection)
                    |> lazy_or(fn() { Ok(0) })
                  })
                  |> commit
                  |> Ok
                })
                |> commit
              })

            // Assert
            actual_value
            |> leave_rows([1])
            |> be_ok()
            |> be_error()
            |> summarise_error()
            |> be_equal("failed CommitRolledBack 22012")
            |> or_fail_with("Expected the inner rollback, and the row 1 kept")
          },
        ),
        it("a failed ROLLBACK after a check error keeps both errors", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              transaction(
                add_connection_interceptor(connection, using: refuse_rollback()),
                database: DatabaseFailed,
                rollback_also_failed: RollbackFailed,
              )
              |> step(fn(transaction_connection) {
                query("SELECT 1")
                |> one(single(int), transaction_connection)
              })
              |> check(require_more_than(_, 1))
              |> commit
            })

          // Assert
          actual_value
          |> be_error()
          |> be_equal(Unavailable(
            "the rollback after a failed step failed",
            RollbackFailed(
              step_error: Invalid("too few rows", NotEnough(found: 1)),
              rollback_error: PostgresError(
                query_name: None,
                sql: Some("ROLLBACK"),
                reason: InterceptorFailed("rollback refused"),
              ),
            ),
          ))
          |> or_fail_with(
            "Expected RollbackFailed with the check error and the rollback error",
          )
        }),
        it("run keeps both errors when the ROLLBACK fails", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              use _transaction_connection <- run_transaction(transaction(
                add_connection_interceptor(connection, using: refuse_rollback()),
                database: DatabaseFailed,
                rollback_also_failed: RollbackFailed,
              ))
              Error(Invalid("too few rows", NotEnough(found: 0)))
            })

          // Assert
          actual_value
          |> be_error()
          |> be_equal(Unavailable(
            "the rollback after a failed step failed",
            RollbackFailed(
              step_error: Invalid("too few rows", NotEnough(found: 0)),
              rollback_error: PostgresError(
                query_name: None,
                sql: Some("ROLLBACK"),
                reason: InterceptorFailed("rollback refused"),
              ),
            ),
          ))
          |> or_fail_with(
            "Expected RollbackFailed with the callback error and the rollback error",
          )
        }),
        it("keep_both joins a step error and a failed ROLLBACK", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              transaction(
                add_connection_interceptor(connection, using: refuse_rollback()),
                database: identity,
                rollback_also_failed: create_rollback_failure,
              )
              |> step(divide_by_zero)
              |> commit
            })

          // Assert
          actual_value
          |> be_error()
          |> summarise_error()
          |> be_equal(
            "unavailable RollbackAlsoFailed invalid 22012, then InterceptorFailed(\"rollback refused\")",
          )
          |> or_fail_with(
            "Expected the division by zero and the rollback error in one error",
          )
        }),
        it(
          "a failed ROLLBACK TO SAVEPOINT keeps both errors, and the outer transaction rolls back",
          fn(pools) {
            // Act
            let actual_value =
              pools
              |> should
              |> run_on_pool(fn(connection) {
                use transaction_connection <- run_transaction(transaction(
                  connection,
                  database: identity,
                  rollback_also_failed: create_rollback_failure,
                ))
                transaction(
                  add_connection_interceptor(
                    transaction_connection,
                    using: refuse_rollback(),
                  ),
                  database: identity,
                  rollback_also_failed: create_rollback_failure,
                )
                |> step(divide_by_zero)
                |> commit
              })

            // Assert
            actual_value
            |> be_error()
            |> summarise_error()
            |> be_equal(
              "unavailable RollbackAlsoFailed invalid 22012, then InterceptorFailed(\"rollback refused\")",
            )
            |> or_fail_with(
              "Expected the division by zero and the savepoint rollback error in one error",
            )
          },
        ),
        it(
          "a nested transaction cannot set an isolation level or read only",
          fn(pools) {
            // Act
            let actual_value =
              pools
              |> should
              |> run_on_pool(fn(connection) {
                transaction(
                  connection,
                  database: identity,
                  rollback_also_failed: create_rollback_failure,
                )
                |> step(fn(transaction_connection) {
                  Ok([
                    transaction(
                      transaction_connection,
                      database: identity,
                      rollback_also_failed: create_rollback_failure,
                    )
                      |> isolation(Serializable)
                      |> step(setting("transaction_isolation", _))
                      |> commit,
                    transaction(
                      transaction_connection,
                      database: identity,
                      rollback_also_failed: create_rollback_failure,
                    )
                      |> set_read_only
                      |> step(setting("transaction_read_only", _))
                      |> commit,
                  ])
                })
                |> commit
              })

            // Assert
            actual_value
            |> be_ok()
            |> summarise_errors()
            |> be_equal(repeat("failed OptionsInNestedTransaction", 2))
            |> or_fail_with("Expected both nested options to be refused")
          },
        ),
        it(
          "a nested transaction after a swallowed error fails at its savepoint",
          fn(pools) {
            // Act
            let actual_value =
              pools
              |> should
              |> run_on_pool(fn(connection) {
                transaction(
                  connection,
                  database: identity,
                  rollback_also_failed: create_rollback_failure,
                )
                |> step(fn(transaction_connection) {
                  divide_by_zero(transaction_connection)
                  |> lazy_or(fn() { Ok(0) })
                })
                |> step(fn(transaction_connection) {
                  transaction(
                    transaction_connection,
                    database: identity,
                    rollback_also_failed: create_rollback_failure,
                  )
                  |> step(setting("transaction_isolation", _))
                  |> commit
                  |> Ok
                })
                |> commit
              })

            // Assert
            actual_value
            |> be_error()
            |> summarise_error()
            |> be_equal("failed CommitRolledBack 22012")
            |> or_fail_with("Expected the commit to roll back")
          },
        ),
      ])
    }),
  )
}

/// The config checks and the answers to COMMIT, with no server.
pub fn unit_tests() -> TestSuite {
  unit.describe("the client with no server", [
    unit.group("config", [
      unit.it("an empty host is InvalidConfig", fn() {
        // Act
        let actual_value =
          config.default_config()
          |> config.host("")
          |> start_pool

        // Assert
        actual_value
        |> should
        |> be_error()
        |> summarise_error()
        |> be_equal("invalid InvalidConfig(InvalidHost(\"\"))")
        |> or_fail_with("Expected the empty host to be refused")
      }),
      unit.it("a port of 0 is InvalidConfig", fn() {
        // Act
        let actual_value =
          config.default_config()
          |> config.port(0)
          |> start_pool

        // Assert
        actual_value
        |> should
        |> be_error()
        |> summarise_error()
        |> be_equal("invalid InvalidConfig(InvalidPort(0))")
        |> or_fail_with("Expected the port 0 to be refused")
      }),
      unit.it("an empty user is InvalidConfig", fn() {
        // Act
        let actual_value =
          config.default_config()
          |> config.user("")
          |> start_pool

        // Assert
        actual_value
        |> should
        |> be_error()
        |> summarise_error()
        |> be_equal("invalid InvalidConfig(EmptyUser)")
        |> or_fail_with("Expected the empty user to be refused")
      }),
      unit.it("a password with a zero byte is InvalidConfig", fn() {
        // Act
        let actual_value =
          config.default_config()
          |> config.password("a\u{0000}b")
          |> start_pool

        // Assert
        actual_value
        |> should
        |> be_error()
        |> summarise_error()
        |> be_equal("invalid InvalidConfig(ZeroByteInPassword)")
        |> or_fail_with("Expected the zero byte in the password to be refused")
      }),
      unit.it("a pool size of 0 is InvalidConfig", fn() {
        // Act
        let actual_value =
          config.default_config()
          |> config.set_pool_size(0)
          |> start_pool

        // Assert
        actual_value
        |> should
        |> be_error()
        |> summarise_error()
        |> be_equal("invalid InvalidConfig(InvalidPoolSize(0))")
        |> or_fail_with("Expected the pool size 0 to be refused")
      }),
    ]),
    unit.group("the answer to COMMIT", [
      unit.it("COMMIT is a commit", fn() {
        // Act
        let actual_value = replay_commit(["COMMIT"], False)

        // Assert
        actual_value
        |> should
        |> be_ok()
        |> be_ok()
        |> be_equal(Nil)
        |> or_fail_with("Expected the tag COMMIT to be a commit")
      }),
      unit.it(
        "ROLLBACK is CommitRolledBack with the report that failed it",
        fn() {
          // Act
          let actual_value = replay_commit(["ROLLBACK"], True)

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> be_error()
          |> summarise_error()
          |> be_equal("failed CommitRolledBack 22012")
          |> or_fail_with("Expected a rollback caused by the division by zero")
        },
      ),
      unit.it("ROLLBACK with no report is CommitRolledBack with no cause", fn() {
        // Act
        let actual_value = replay_commit(["ROLLBACK"], False)

        // Assert
        actual_value
        |> should
        |> be_ok()
        |> be_error()
        |> summarise_error()
        |> be_equal("failed CommitRolledBack(None)")
        |> or_fail_with("Expected a rollback with no cause")
      }),
      unit.it("other tags are UnexpectedCommitAnswer", fn() {
        // Act
        let actual_value = replay_commit(["COMMIT", "COMMIT"], False)

        // Assert
        actual_value
        |> should
        |> be_ok()
        |> be_error()
        |> summarise_error()
        |> be_equal("failed UnexpectedCommitAnswer([\"COMMIT\", \"COMMIT\"])")
        |> or_fail_with("Expected two COMMIT tags to be unexpected")
      }),
    ]),
    unit.group("a pool that cannot connect", [
      unit.it("a query on a pool with no server is Unavailable", fn() {
        // Arrange
        // Nothing listens on port 5449 on localhost.
        let config =
          config.default_config()
          |> config.host("localhost")
          |> config.port(5449)
          |> config.set_pool_size(1)
          |> config.set_checkout_timeout(300)
          |> config.set_query_timeout(config.TimeoutAfter(milliseconds: 1000))

        // Act
        let actual_value =
          config
          |> should
          |> run_on_started_pool(fn(connection) {
            query("SELECT 1") |> all(single(int), connection)
          })

        // Assert
        actual_value
        |> be_error()
        |> have_kind_name()
        |> be_equal("unavailable")
        |> or_fail_with("Expected the query to be unavailable")
      }),
    ]),
  ])
}

// The server can return several command tags for one simple query. Feed
// the complete transcript through the same transaction API as an app.
fn replay_commit(tags: List(String), failed: Bool) {
  let finish = record_command("COMMIT", tags)
  let tail = case failed {
    False -> [finish]
    True -> [
      RecordedEntry(
        "sql\nSELECT 1 / 0",
        RecordedSql(
          "SELECT 1 / 0",
          Error(RecordedSqlFailure(division_error(), 0)),
        ),
      ),
      finish,
    ]
  }
  use held <- try(
    start_playback(Recording([record_command("BEGIN", ["BEGIN"]), ..tail])),
  )
  let outcome =
    transaction(
      held,
      database: identity,
      rollback_also_failed: create_rollback_failure,
    )
    |> run_transaction(run_body(_, failed))
  stop_pool(held)
  Ok(outcome)
}

fn run_body(held, failed) {
  case failed {
    False -> Ok(Nil)
    True -> accept_division_failure(run_sql("SELECT 1 / 0", held))
  }
}

fn accept_division_failure(result) {
  case result {
    Error(Invalid(
      _,
      PostgresError(
        _,
        _,
        SqlStatementFailed(
          server_error: ServerError(sql_state: DivisionByZero, ..),
          ..,
        ),
      ),
    )) -> Ok(Nil)
    other -> other
  }
}

fn record_command(sql, tags) {
  RecordedEntry(
    "sql\n" <> sql,
    RecordedSql(sql, Ok(list.map(tags, create_result))),
  )
}

fn create_result(tag) {
  CommandResult(rows: [], tag:, count: 0)
}
