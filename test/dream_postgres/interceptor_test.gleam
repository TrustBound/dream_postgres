//// Interceptors: the outcome builders and the chain of the runners with
//// no server, then the chain of the client on PostgreSQL 16 to 19.

import dream_postgres/codec.{field, int, text}
import dream_postgres/config.{intercept}
import dream_postgres/copy.{run_copy_from}
import dream_postgres/error.{
  ColumnTypeMismatch, InterceptorFailed, ParameterTypeMismatch, UnknownType,
}
import dream_postgres/interceptor.{
  SqlAnswer, StatementAnswer, column, command, connection_lost, copy_to_rows,
  create_server_error, refuse, rows, timeout,
}
import dream_postgres/pool.{add_connection_interceptor}
import dream_postgres/query.{
  add_secret_parameter, affected, all, named, one, parameter, query, run_sql,
}
import dream_postgres/raw.{
  Base, Binary, CommandResult, StatementDescription, TypeDescription,
}
import dream_postgres/row.{single}
import dream_postgres/sql_state.{DeadlockDetected}
import dream_postgres/table.{table}
import dream_postgres/transaction.{
  commit, create_rollback_failure, step, transaction,
}
import dream_test/context.{setup}
import dream_test/matchers.{
  be_equal, be_error, be_ok, contain_string, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit
import dream_test/unit_context.{before_all, describe, group, it}
import fixtures/client_statements.{insert}
import fixtures/column_description.{new}
import fixtures/copy_users.{user_fields, users}
import fixtures/interceptors.{
  answer_with, append_to_sql, count_copy_rows_twice, count_first_row_fields,
  fail_named, refuse_with_request_text, replace_sql, send_tags_to,
}
import fixtures/no_database
import fixtures/posts.{reader, sql}
import fixtures/server_pools.{choose_version, start, stop}
import fixtures/server_versions.{group_name}
import gleam/erlang/process.{new_subject}
import gleam/function.{identity}
import gleam/list.{map}
import matchers/have_cause.{have_cause}
import matchers/have_kind_name.{have_kind_name}
import matchers/have_message.{have_message}
import matchers/have_reason.{have_reason}
import matchers/leave_rows.{leave_rows}
import matchers/not_contain_text.{not_contain_text}
import matchers/receive_message.{receive_message}
import matchers/run_on_configured_pool.{run_on_configured_pool}
import matchers/run_on_pool.{run_on_pool}
import matchers/run_with_table.{run_with_table}

/// The outcome builders, and the chain of the public query runners.
pub fn unit_tests() -> TestSuite {
  unit.describe("interceptors with no server", [
    unit.it("rows refuses a field that its column type does not take", fn() {
      // Act
      let actual_value = rows([column("id", "text")], [[field(int, 1)]])

      // Assert
      actual_value
      |> should
      |> be_error()
      |> be_equal(ParameterTypeMismatch(
        position: 1,
        database_type: "text",
        codec: "int",
      ))
      |> or_fail_with("Expected the int field to be refused for text")
    }),
    unit.it(
      "copy_to_rows refuses a field that its column type does not take",
      fn() {
        // Act
        let actual_value =
          copy_to_rows([column("id", "text")], [[field(int, 1)]])

        // Assert
        actual_value
        |> should
        |> be_error()
        |> be_equal(ParameterTypeMismatch(
          position: 1,
          database_type: "text",
          codec: "int",
        ))
        |> or_fail_with("Expected the int field to be refused for text")
      },
    ),
    unit.it("an interceptor can read the rows of a copy_from twice", fn() {
      // Act
      let count =
        run_copy_from(
          add_connection_interceptor(
            no_database.connection(),
            using: count_copy_rows_twice,
          ),
          into: table("users"),
          columns: ["id", "email"],
          rows: users(),
          write: user_fields,
        )

      // Assert
      count
      |> should
      |> be_ok()
      |> be_equal(6)
      |> or_fail_with("Expected the three rows counted on each read")
    }),
    unit.it("an interceptor reads each field of a copy_from row", fn() {
      // Act
      let count =
        run_copy_from(
          add_connection_interceptor(
            no_database.connection(),
            using: count_first_row_fields,
          ),
          into: table("users"),
          columns: ["id", "email"],
          rows: users(),
          write: user_fields,
        )

      // Assert
      count
      |> should
      |> be_ok()
      |> be_equal(2)
      |> or_fail_with("Expected the id and email fields of the first row")
    }),
    unit.it("an interceptor reads no row of an empty copy_from", fn() {
      // Act
      let count =
        run_copy_from(
          add_connection_interceptor(
            no_database.connection(),
            using: count_first_row_fields,
          ),
          into: table("users"),
          columns: ["id", "email"],
          rows: [],
          write: user_fields,
        )

      // Assert
      count
      |> should
      |> be_ok()
      |> be_equal(0)
      |> or_fail_with("Expected no row to read")
    }),
    unit.it("command gives the row count of its tag to affected", fn() {
      // Act
      let actual_value =
        affected(
          query(sql()) |> parameter(int, 7),
          add_connection_interceptor(
            no_database.connection(),
            using: answer_with(command("UPDATE 3")),
          ),
        )

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal(3)
      |> or_fail_with("Expected the row count 3 of the tag UPDATE 3")
    }),
    unit.it("a simulated timeout is a timeout", fn() {
      // Act
      let actual_value =
        all(
          query(sql()) |> parameter(int, 7),
          reader(),
          add_connection_interceptor(
            no_database.connection(),
            using: answer_with(Error(timeout())),
          ),
        )

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_kind_name()
      |> be_equal("timeout")
      |> or_fail_with("Expected the simulated timeout to be timeout")
    }),
    unit.it("a simulated lost connection is unavailable", fn() {
      // Act
      let actual_value =
        all(
          query(sql()) |> parameter(int, 7),
          reader(),
          add_connection_interceptor(
            no_database.connection(),
            using: answer_with(Error(connection_lost())),
          ),
        )

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_kind_name()
      |> be_equal("unavailable")
      |> or_fail_with(
        "Expected the simulated lost connection to be unavailable",
      )
    }),
    unit.it("string.inspect of a request marks a secret parameter", fn() {
      // Act
      let actual_value =
        query("SELECT $1")
        |> add_secret_parameter(text, "hunter2")
        |> one(
          single(text),
          add_connection_interceptor(
            no_database.connection(),
            using: refuse_with_request_text(),
          ),
        )

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_message()
      |> contain_string("Secret")
      |> or_fail_with("Expected the secret mark in the request text")
    }),
    unit.it("string.inspect of a request holds no secret value", fn() {
      // Act
      let actual_value =
        query("SELECT $1")
        |> add_secret_parameter(text, "hunter2")
        |> one(
          single(text),
          add_connection_interceptor(
            no_database.connection(),
            using: refuse_with_request_text(),
          ),
        )

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_message()
      |> not_contain_text("hunter2")
      |> or_fail_with("Expected no secret value in the request text")
    }),
    unit.it("the answer of a `run_sql` call to a statement is refused", fn() {
      // Act
      let actual_value =
        all(
          query(sql()) |> parameter(int, 7),
          reader(),
          add_connection_interceptor(
            no_database.connection(),
            using: answer_with(Ok(SqlAnswer(results: []))),
          ),
        )

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(InterceptorFailed(
        reason: "an interceptor answered a statement with the answer of another kind of request",
      ))
      |> or_fail_with(
        "Expected a `run_sql` call answer to a statement to be refused",
      )
    }),
    unit.it("an answer with no type for its column gives UnknownType", fn() {
      // Act
      let actual_value =
        all(
          query(sql()) |> parameter(int, 7),
          single(int),
          add_connection_interceptor(
            no_database.connection(),
            using: answer_with(
              Ok(StatementAnswer(
                description: StatementDescription(parameters: [], columns: [
                  new("id", 99),
                ]),
                types: [],
                result: CommandResult(rows: [], tag: "SELECT 0", count: 0),
              )),
            ),
          ),
        )

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(UnknownType(type_id: 99))
      |> or_fail_with("Expected UnknownType for the column type 99")
    }),
    unit.it("an answer reads with the types it gives", fn() {
      // Act
      let actual_value =
        one(
          query(sql()) |> parameter(int, 7),
          single(int),
          add_connection_interceptor(
            no_database.connection(),
            using: answer_with(
              Ok(StatementAnswer(
                description: StatementDescription(parameters: [], columns: [
                  new("id", 99),
                ]),
                types: [
                  TypeDescription(
                    id: 99,
                    schema: "pg_catalog",
                    name: "int4",
                    kind: Base,
                  ),
                ],
                result: CommandResult(
                  rows: [[Binary(<<5:size(32)>>)]],
                  tag: "SELECT 1",
                  count: 1,
                ),
              )),
            ),
          ),
        )

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal(5)
      |> or_fail_with("Expected the cell of the answer read as 5")
    }),
  ])
}

/// The chain of the client on each driver server.
pub fn tests() -> TestSuite {
  describe(
    "interceptors on PostgreSQL 16 to 19",
    setup(start, teardown: stop),
    map(server_versions.all(), fn(version) {
      group(group_name(version), [
        before_all(choose_version(version)),
        it(
          "interceptors change the SQL in the order they were added",
          fn(pools) {
            // Act
            let actual_value =
              pools
              |> should
              |> run_on_pool(fn(connection) {
                query("SELECT 'x'::text")
                |> one(
                  single(text),
                  connection
                    |> add_connection_interceptor(using: append_to_sql(
                      " || 'a'",
                    ))
                    |> add_connection_interceptor(using: append_to_sql(
                      " || 'b'",
                    )),
                )
              })

            // Assert
            actual_value
            |> be_ok()
            |> be_equal("xab")
            |> or_fail_with("Expected the first interceptor to change it first")
          },
        ),
        it("a changed SQL is still checked against the codecs", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              query("SELECT 1")
              |> one(
                single(int),
                add_connection_interceptor(
                  connection,
                  using: replace_sql("SELECT 'one'::text AS word"),
                ),
              )
            })

          // Assert
          actual_value
          |> be_error()
          |> have_cause()
          |> have_reason()
          |> be_equal(ColumnTypeMismatch(
            position: 1,
            name: "word",
            database_type: "text",
            codec: "int",
          ))
          |> or_fail_with("Expected the changed SQL to fail the int reader")
        }),
        it("an interceptor of the config changes the SQL", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_configured_pool(
              intercept(_, append_to_sql(" || 'a'")),
              fn(connection) {
                query("SELECT 'x'::text") |> one(single(text), connection)
              },
            )

          // Assert
          actual_value
          |> be_ok()
          |> be_equal("xa")
          |> or_fail_with("Expected the interceptor of the config to run")
        }),
        it("an interceptor that watches sees the outcome", fn(pools) {
          // Arrange
          let seen = new_subject()

          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              query("SELECT generate_series(1, 2)")
              |> affected(add_connection_interceptor(
                connection,
                using: send_tags_to(seen),
              ))
            })

          // Assert
          actual_value
          |> receive_message(seen, within: 1000)
          |> be_equal(Ok("SELECT 2"))
          |> or_fail_with("Expected the watcher to see the tag SELECT 2")
        }),
        it("an interceptor watches a `run_sql` call", fn(pools) {
          // Arrange
          let seen = new_subject()

          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              run_sql(
                "SELECT 1; SELECT 2",
                add_connection_interceptor(
                  connection,
                  using: send_tags_to(seen),
                ),
              )
            })

          // Assert
          actual_value
          |> receive_message(seen, within: 1000)
          |> be_equal(Ok("SELECT 1, SELECT 1"))
          |> or_fail_with("Expected the watcher to see both tags")
        }),
        it("an interceptor answers without the database", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              query("SELECT id, title FROM no_such_table")
              |> named("post.list")
              |> all(
                reader(),
                add_connection_interceptor(
                  connection,
                  using: answer_with(
                    rows([column("id", "int4"), column("title", "text")], [
                      [
                        field(int, 1),
                        field(text, "First"),
                      ],
                      [
                        field(int, 2),
                        field(text, "Second"),
                      ],
                    ]),
                  ),
                ),
              )
            })

          // Assert
          actual_value
          |> be_ok()
          |> be_equal([#(1, "First"), #(2, "Second")])
          |> or_fail_with("Expected the two rows of the interceptor")
        }),
        it("an interceptor refuses a query", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              insert(
                "no_such_table",
                1,
                add_connection_interceptor(
                  connection,
                  using: answer_with(Error(refuse("read only"))),
                ),
              )
            })

          // Assert
          actual_value
          |> be_error()
          |> have_cause()
          |> have_reason()
          |> be_equal(InterceptorFailed(reason: "read only"))
          |> or_fail_with("Expected the refusal of the interceptor")
        }),
        it("the statement answer to a `run_sql` call is refused", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              run_sql(
                "SELECT 1",
                add_connection_interceptor(
                  connection,
                  using: answer_with(command("SELECT 1")),
                ),
              )
            })

          // Assert
          actual_value
          |> be_error()
          |> have_cause()
          |> have_reason()
          |> be_equal(InterceptorFailed(
            reason: "an interceptor answered a `run_sql` call with the answer of another kind of request",
          ))
          |> or_fail_with(
            "Expected a statement answer to a `run_sql` call refused",
          )
        }),
        it("a simulated deadlock is retry", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              query("SELECT 1")
              |> named("post.create")
              |> one(
                single(int),
                add_connection_interceptor(
                  connection,
                  using: fail_named(
                    "post.create",
                    create_server_error(DeadlockDetected, "deadlock detected"),
                  ),
                ),
              )
            })

          // Assert
          actual_value
          |> be_error()
          |> have_kind_name()
          |> be_equal("retry")
          |> or_fail_with("Expected the simulated deadlock to be retry")
        }),
        it("a simulated error in a transaction rolls it back", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_table("intercepted_rows", fn(held) {
              transaction(
                add_connection_interceptor(
                  held,
                  using: fail_named(
                    "post.create",
                    create_server_error(DeadlockDetected, "deadlock detected"),
                  ),
                ),
                database: identity,
                rollback_also_failed: create_rollback_failure,
              )
              |> step(insert("intercepted_rows", 1, _))
              |> step(fn(transaction_connection) {
                query("INSERT INTO intercepted_rows (id) VALUES (2)")
                |> named("post.create")
                |> affected(transaction_connection)
              })
              |> commit
            })

          // Assert
          actual_value
          |> leave_rows([])
          |> be_error()
          |> have_kind_name()
          |> be_equal("retry")
          |> or_fail_with("Expected the rollback and the deadlock as retry")
        }),
      ])
    }),
  )
}
