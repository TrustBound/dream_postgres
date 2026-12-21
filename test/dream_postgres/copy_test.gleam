//// `copy_from` and `copy_to` on PostgreSQL 16 to 19.
////
//// Each server has one pool for all of its tests. A test that writes rows
//// holds one connection and makes its own temporary table on it, so no
//// table stays on the server.

import dream_postgres/codec
import dream_postgres/copy.{run_copy_from, run_copy_to}
import dream_postgres/pool
import dream_postgres/query.{parameter, query}
import dream_postgres/row.{single}
import dream_postgres/table.{create_table_in_schema, table}
import dream_postgres/transaction.{
  commit, create_rollback_failure, step, transaction,
}
import dream_test/context.{setup}
import dream_test/matchers.{be_equal, be_error, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit_context.{before_all, describe, group, it}
import fixtures/client_statements.{divide_by_zero, insert}
import fixtures/copy_users.{
  User, custom_id_fields, custom_int4_row, id_fields, ids, text_id_fields,
  user_fields, user_row, users,
}
import fixtures/interceptors.{make_sql}
import fixtures/server_pools.{choose_version, start, stop}
import fixtures/server_versions.{group_name}
import gleam/function.{identity}
import gleam/int.{add}
import gleam/list.{prepend, repeat, reverse}
import gleam/option.{None}
import gleam/pair.{new}
import gleam/result.{try, try_recover}
import matchers/leave_rows.{leave_rows}
import matchers/run_on_pool.{run_on_pool}
import matchers/run_with_table.{run_with_table}
import matchers/run_with_temporary_table.{run_with_temporary_table}
import matchers/summarise_error.{summarise_error}
import matchers/summarise_errors.{summarise_errors}

/// COPY on each driver server, with one pool for each server.
pub fn tests() -> TestSuite {
  describe(
    "COPY on PostgreSQL 16 to 19",
    setup(start, teardown: stop),
    list.map(server_versions.all(), fn(version) {
      group(group_name(version), [
        before_all(choose_version(version)),
        it("copy_from stores rows that copy_to reads back", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_temporary_table(
              "copy_users",
              "(id int4, email text)",
              fn(held) {
                use stored <- try(run_copy_from(
                  held,
                  into: table("copy_users"),
                  columns: ["id", "email"],
                  rows: users(),
                  write: user_fields,
                ))
                run_copy_to(
                  query("SELECT id, email FROM copy_users ORDER BY id"),
                  held,
                  read: user_row(),
                  from: [],
                  with: prepend,
                )
                |> result.map(new(stored, _))
              },
            )

          // Assert
          actual_value
          |> be_ok()
          |> be_equal(#(3, reverse(users())))
          |> or_fail_with("Expected the three users stored and read back")
        }),
        it("copy_from stores a NULL field as NULL", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_temporary_table(
              "copy_null_users",
              "(id int4, email text)",
              fn(held) {
                use _stored <- try(run_copy_from(
                  held,
                  into: table("copy_null_users"),
                  columns: ["id", "email"],
                  rows: users(),
                  write: user_fields,
                ))
                query("SELECT id FROM copy_null_users WHERE email IS NULL")
                |> query.all(single(codec.int), held)
              },
            )

          // Assert
          actual_value
          |> be_ok()
          |> be_equal([2])
          |> or_fail_with("Expected the user 2 with a NULL email")
        }),
        it(
          "copy_from that an interceptor made a `run_sql` call is refused",
          fn(pools) {
            // Act
            let actual_value =
              pools
              |> should
              |> run_on_pool(fn(pool) {
                run_copy_from(
                  pool.add_connection_interceptor(pool, using: make_sql()),
                  into: table("copy_users"),
                  columns: ["id", "email"],
                  rows: users(),
                  write: user_fields,
                )
              })

            // Assert
            actual_value
            |> be_error()
            |> summarise_error()
            |> be_equal(
              "failed InterceptorFailed(\"an interceptor changed a COPY FROM into another kind of request\")",
            )
            |> or_fail_with("Expected the changed request refused")
          },
        ),
        it("copy_from with no rows stores none", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_table("copy_no_rows", run_copy_from(
              _,
              into: table("copy_no_rows"),
              columns: ["id"],
              rows: [],
              write: id_fields,
            ))

          // Assert
          actual_value
          |> leave_rows([])
          |> be_ok()
          |> be_equal(0)
          |> or_fail_with("Expected no row stored")
        }),
        it("copy_from sends many rows in several chunks on a pool", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_table("copy_many_rows", run_copy_from(
              _,
              into: table("copy_many_rows"),
              columns: ["id"],
              rows: ids(10_000),
              write: id_fields,
            ))

          // Assert
          actual_value
          |> leave_rows(ids(10_000))
          |> be_ok()
          |> be_equal(10_000)
          |> or_fail_with("Expected the 10000 rows stored")
        }),
        it("copy_from quotes odd table and column names", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_temporary_table(
              "\"Odd \"\"Table\"\".x\"",
              "(\"Mixed Case\" int4, \"we\"\"ird\" text)",
              fn(held) {
                use stored <- try(run_copy_from(
                  held,
                  into: table("Odd \"Table\".x"),
                  columns: ["Mixed Case", "we\"ird"],
                  rows: users(),
                  write: user_fields,
                ))
                run_copy_to(
                  query(
                    "SELECT \"Mixed Case\", \"we\"\"ird\" FROM \"Odd \"\"Table\"\".x\" ORDER BY 1",
                  ),
                  held,
                  read: user_row(),
                  from: [],
                  with: prepend,
                )
                |> result.map(new(stored, _))
              },
            )

          // Assert
          actual_value
          |> be_ok()
          |> be_equal(#(3, reverse(users())))
          |> or_fail_with("Expected the users in the table with odd names")
        }),
        it("copy_from stores rows in a table named with its schema", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_temporary_table(
              "copy_schema_users",
              "(id int4, email text)",
              fn(held) {
                use stored <- try(run_copy_from(
                  held,
                  into: create_table_in_schema("pg_temp", "copy_schema_users"),
                  columns: ["id", "email"],
                  rows: users(),
                  write: user_fields,
                ))
                run_copy_to(
                  query(
                    "SELECT id, email FROM pg_temp.copy_schema_users ORDER BY 1",
                  ),
                  held,
                  read: user_row(),
                  from: [],
                  with: prepend,
                )
                |> result.map(new(stored, _))
              },
            )

          // Assert
          actual_value
          |> be_ok()
          |> be_equal(#(3, reverse(users())))
          |> or_fail_with("Expected the users in pg_temp.copy_schema_users")
        }),
        it(
          "copy_from refuses a codec that does not take a column's type before any row",
          fn(pools) {
            // Act
            let actual_value =
              pools
              |> should
              |> run_with_table("copy_wrong_codec_rows", run_copy_from(
                _,
                into: table("copy_wrong_codec_rows"),
                columns: ["id"],
                rows: [1, 2],
                write: text_id_fields,
              ))

            // Assert
            actual_value
            |> leave_rows([])
            |> be_error()
            |> summarise_error()
            |> be_equal("failed ParameterTypeMismatch(1, \"int4\", \"text\")")
            |> or_fail_with("Expected the text codec refused for int4")
          },
        ),
        it("copy_from refuses a codec in the text format", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_table("copy_text_codec_rows", run_copy_from(
              _,
              into: table("copy_text_codec_rows"),
              columns: ["id"],
              rows: [1, 2],
              write: custom_id_fields,
            ))

          // Assert
          actual_value
          |> leave_rows([])
          |> be_error()
          |> summarise_error()
          |> be_equal("failed CopyNeedsBinaryCodec(1, \"id\", \"int4\")")
          |> or_fail_with("Expected the codec in the text format refused")
        }),
        it(
          "copy_from stores no row when a later row cannot be written",
          fn(pools) {
            // Act
            let actual_value =
              pools
              |> should
              |> run_with_table("copy_later_failure_rows", run_copy_from(
                _,
                into: table("copy_later_failure_rows"),
                columns: ["id"],
                rows: [1, 2, 3_000_000_000],
                write: id_fields,
              ))

            // Assert
            actual_value
            |> leave_rows([])
            |> be_error()
            |> summarise_error()
            |> be_equal(
              "invalid EncodeFailed(1, \"3000000000 is out of range for int4\")",
            )
            |> or_fail_with("Expected the third row refused and no row stored")
          },
        ),
        it("copy_from gives the error of a row the server refuses", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_temporary_table(
              "copy_unique_users",
              "(id int4 PRIMARY KEY, email text)",
              run_copy_from(
                _,
                into: table("copy_unique_users"),
                columns: ["id", "email"],
                rows: [User(id: 1, email: None), User(id: 1, email: None)],
                write: user_fields,
              ),
            )

          // Assert
          actual_value
          |> be_error()
          |> summarise_error()
          |> be_equal("conflict 23505")
          |> or_fail_with("Expected the second id 1 to violate the key")
        }),
        it("copy_from into a table that does not exist fails", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(run_copy_from(
              _,
              into: table("copy_missing_table"),
              columns: ["id"],
              rows: [1],
              write: id_fields,
            ))

          // Assert
          actual_value
          |> be_error()
          |> summarise_error()
          |> be_equal("failed 42P01")
          |> or_fail_with("Expected the missing table as 42P01")
        }),
        it(
          "copy_from inside a transaction that rolls back stores nothing",
          fn(pools) {
            // Act
            let actual_value =
              pools
              |> should
              |> run_with_table("copy_rolled_back_rows", fn(held) {
                transaction(
                  held,
                  database: identity,
                  rollback_also_failed: create_rollback_failure,
                )
                |> step(run_copy_from(
                  _,
                  into: table("copy_rolled_back_rows"),
                  columns: ["id"],
                  rows: [1, 2, 3],
                  write: id_fields,
                ))
                |> step(divide_by_zero)
                |> commit
              })

            // Assert
            actual_value
            |> leave_rows([])
            |> be_error()
            |> summarise_error()
            |> be_equal("invalid 22012")
            |> or_fail_with("Expected the rollback to leave no row")
          },
        ),
        it("copy_to folds over a result of many chunks", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(run_copy_to(
              query("SELECT g FROM generate_series(1, 20000) AS g"),
              _,
              read: single(codec.int),
              from: 0,
              with: add,
            ))

          // Assert
          actual_value
          |> be_ok()
          |> be_equal(200_010_000)
          |> or_fail_with("Expected the sum of 1 to 20000")
        }),
        it("copy_to stops at a row that the reader cannot read", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(run_copy_to(
              query(
                "SELECT NULLIF(g, 3) AS id FROM generate_series(1, 5000) AS g",
              ),
              _,
              read: single(codec.int),
              from: 0,
              with: add,
            ))

          // Assert
          actual_value
          |> be_error()
          |> summarise_error()
          |> be_equal("failed UnexpectedNull(1, \"id\")")
          |> or_fail_with("Expected the NULL of row 3 to stop the COPY")
        }),
        it(
          "the connection serves the next call after a stopped copy_to",
          fn(pools) {
            // Act
            let actual_value =
              pools
              |> should
              |> run_with_table("copy_after_stop_rows", fn(held) {
                run_copy_to(
                  query(
                    "SELECT NULLIF(g, 3) AS id FROM generate_series(1, 5000) AS g",
                  ),
                  held,
                  read: single(codec.int),
                  from: 0,
                  with: add,
                )
                |> try_recover(fn(_stopped) {
                  insert("copy_after_stop_rows", 1, held)
                })
              })

            // Assert
            actual_value
            |> leave_rows([1])
            |> be_ok()
            |> be_equal(1)
            |> or_fail_with("Expected the insert after the stop to run")
          },
        ),
        it("copy_to gives the error of the server during the copy", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(run_copy_to(
              query("SELECT 1 / (g - 3) AS id FROM generate_series(1, 5) AS g"),
              _,
              read: single(codec.int),
              from: 0,
              with: add,
            ))

          // Assert
          actual_value
          |> be_error()
          |> summarise_error()
          |> be_equal("invalid 22012")
          |> or_fail_with("Expected the division by zero of row 3")
        }),
        it("copy_to refuses a query with parameters", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              [
                run_copy_to(
                  query("SELECT $1::int4 AS id") |> parameter(codec.int, 1),
                  connection,
                  read: single(codec.int),
                  from: 0,
                  with: add,
                ),
                run_copy_to(
                  query("SELECT $1::int4 AS id"),
                  connection,
                  read: single(codec.int),
                  from: 0,
                  with: add,
                ),
              ]
            })

          // Assert
          actual_value
          |> summarise_errors()
          |> be_equal(repeat("failed CopyQueryHasParameters(1)", 2))
          |> or_fail_with("Expected a given and an unset parameter refused")
        }),
        it(
          "copy_to refuses a reader with a codec in the text format",
          fn(pools) {
            // Act
            let actual_value =
              pools
              |> should
              |> run_on_pool(run_copy_to(
                query("SELECT 1::int4 AS id"),
                _,
                read: custom_int4_row(),
                from: 0,
                with: add,
              ))

            // Assert
            actual_value
            |> be_error()
            |> summarise_error()
            |> be_equal("failed CopyNeedsBinaryCodec(1, \"id\", \"int4\")")
            |> or_fail_with("Expected the codec in the text format refused")
          },
        ),
      ])
    }),
  )
}
