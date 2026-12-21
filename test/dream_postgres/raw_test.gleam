//// Tests of the values of an answer, `dream_postgres/raw`: the answers that
//// an interceptor builds or changes, and the answers that the database
//// gives, as an interceptor sees them. The tests with a database run on
//// PostgreSQL 16.

import dream_postgres/codec.{int, text}
import dream_postgres/interceptor.{StatementAnswer}
import dream_postgres/pool.{add_connection_interceptor, run_with_connection}
import dream_postgres/query.{
  affected, all, named, one, parameter, query, run_sql,
}
import dream_postgres/raw.{
  Array, Base, ColumnDescription, CommandResult, Composite, Domain, Enum,
  Multirange, Null, Pseudo, Range, StatementDescription, Text, TypeDescription,
}
import dream_postgres/row.{single}
import dream_postgres/transaction.{
  commit, create_rollback_failure, step, transaction,
}
import dream_test/context.{setup}
import dream_test/matchers.{
  be_equal, be_error, be_ok, contain, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit
import dream_test/unit_context.{before_all, describe, group, it}
import fixtures/answer_watcher.{watched}
import fixtures/deactivate_all_users.{run}
import fixtures/interceptors.{answer_with}
import fixtures/no_database
import fixtures/optional_pair_row.{reader}
import fixtures/server_pools.{choose_version, start, stop}
import gleam/erlang/process.{new_subject}
import gleam/function.{identity}
import gleam/option.{None}
import gleam/result.{try}
import matchers/extract_answer_description.{extract_answer_description}
import matchers/extract_answer_result.{extract_answer_result}
import matchers/extract_answer_types.{extract_answer_types}
import matchers/extract_column_origins.{extract_column_origins}
import matchers/extract_description_columns.{extract_description_columns}
import matchers/extract_parameter_type_ids.{extract_parameter_type_ids}
import matchers/extract_type_kind.{extract_type_kind}
import matchers/extract_type_modifiers.{extract_type_modifiers}
import matchers/find_type_named.{find_type_named}
import matchers/have_kind_name.{have_kind_name}
import matchers/receive_message.{receive_message}
import matchers/run_in_rolled_back_transaction.{run_in_rolled_back_transaction}
import matchers/run_on_pool.{run_on_pool}
import snippets/answer_three_updates.{answer_three_updates}
import snippets/answer_transaction_commands.{answer_transaction_commands}
import snippets/answer_with_a_mood.{answer_with_a_mood}
import snippets/hide_first_column.{hide_first_column}
import snippets/mood_codec.{Sad, mood_codec}
import snippets/refuse_password_columns.{refuse_password_columns}

/// The answers that an interceptor builds, with no database.
pub fn unit_tests() -> TestSuite {
  unit.describe("answers that an interceptor builds", [
    unit.it(
      "an interceptor answers BEGIN and COMMIT, so a transaction commits with no database",
      fn() {
        // Arrange
        let connection =
          no_database.connection()
          |> add_connection_interceptor(using: answer_three_updates)
          |> add_connection_interceptor(using: answer_transaction_commands)

        // Act
        let committed =
          transaction(
            connection,
            database: identity,
            rollback_also_failed: create_rollback_failure,
          )
          |> step(run)
          |> commit

        // Assert
        committed
        |> should
        |> be_ok()
        |> be_equal(3)
        |> or_fail_with("Expected the transaction to commit with 3 users")
      },
    ),
    unit.it("an answer with an enum column reads with the enum's codec", fn() {
      // Act
      let mood =
        query("SELECT mood FROM users WHERE name = $1")
        |> parameter(text, "Ana")
        |> named("user.mood")
        |> one(
          single(mood_codec()),
          add_connection_interceptor(
            no_database.connection(),
            using: answer_with_a_mood,
          ),
        )

      // Assert
      mood
      |> should
      |> be_ok()
      |> be_equal(Sad)
      |> or_fail_with("Expected the mood of the answer")
    }),
    unit.it(
      "an answer with a cell in text form reads with the column's codec",
      fn() {
        // Arrange
        let answer =
          Ok(StatementAnswer(
            description: StatementDescription(parameters: [], columns: [
              ColumnDescription(
                name: "name",
                type_id: 25,
                type_modifier: -1,
                table_id: 0,
                column_number: 0,
              ),
            ]),
            types: [
              TypeDescription(
                id: 25,
                schema: "pg_catalog",
                name: "text",
                kind: Base,
              ),
            ],
            result: CommandResult(
              rows: [[Text(<<"Ana":utf8>>)]],
              tag: "SELECT 1",
              count: 1,
            ),
          ))

        // Act
        let name =
          query("SELECT name FROM users")
          |> one(
            single(text),
            add_connection_interceptor(
              no_database.connection(),
              using: answer_with(answer),
            ),
          )

        // Assert
        name
        |> should
        |> be_ok()
        |> be_equal("Ana")
        |> or_fail_with("Expected the name of the answer")
      },
    ),
  ])
}

/// The answers of the database, as an interceptor sees and changes them.
pub fn tests() -> TestSuite {
  describe("answers of the database", setup(start, teardown: stop), [
    group("PostgreSQL 16", [
      before_all(choose_version(16)),
      it("an interceptor hides the first column of every row", fn(pools) {
        // Act
        let actual_value =
          pools
          |> should
          |> run_on_pool(fn(connection) {
            query("SELECT 'secret', 'kept'")
            |> all(
              reader(),
              add_connection_interceptor(connection, using: hide_first_column),
            )
          })

        // Assert
        actual_value
        |> be_ok()
        |> be_equal([#(None, "kept")])
        |> or_fail_with("Expected NULL in place of the first column")
      }),
      it("an interceptor refuses an answer with a password column", fn(pools) {
        // Act
        let actual_value =
          pools
          |> should
          |> run_on_pool(fn(connection) {
            query("SELECT 'hash' AS password")
            |> one(
              single(text),
              add_connection_interceptor(
                connection,
                using: refuse_password_columns,
              ),
            )
          })

        // Assert
        actual_value
        |> be_error()
        |> have_kind_name()
        |> be_equal("failed")
        |> or_fail_with("Expected the answer to be refused")
      }),
      it(
        "an interceptor lets through an answer with no password column",
        fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              query("SELECT 'Ana' AS name")
              |> one(
                single(text),
                add_connection_interceptor(
                  connection,
                  using: refuse_password_columns,
                ),
              )
            })

          // Assert
          actual_value
          |> be_ok()
          |> be_equal("Ana")
          |> or_fail_with("Expected the name")
        },
      ),
      it(
        "an answer holds the rows, the command tag and the row count",
        fn(pools) {
          // Arrange
          let seen = new_subject()

          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              query("SELECT NULL::int4")
              |> affected(watched(connection, sending_to: seen))
            })

          // Assert
          actual_value
          |> receive_message(seen, within: 1000)
          |> be_ok()
          |> extract_answer_result()
          |> be_equal(CommandResult(rows: [[Null]], tag: "SELECT 1", count: 1))
          |> or_fail_with("Expected one row with a NULL")
        },
      ),
      it(
        "an answer says which table and column each result column comes from",
        fn(pools) {
          // Arrange
          let seen = new_subject()

          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(connection) {
              query("SELECT relname FROM pg_class LIMIT 1")
              |> affected(watched(connection, sending_to: seen))
            })

          // Assert
          actual_value
          |> receive_message(seen, within: 1000)
          |> be_ok()
          |> extract_answer_description()
          |> extract_description_columns()
          |> extract_column_origins()
          |> be_equal([#("relname", 1259, 2)])
          |> or_fail_with("Expected the column relname of pg_class")
        },
      ),
      it("an answer gives the length of a varchar column", fn(pools) {
        // Arrange
        let seen = new_subject()

        // Act
        let actual_value =
          pools
          |> should
          |> run_on_pool(fn(connection) {
            query("SELECT 'a'::varchar(20)")
            |> affected(watched(connection, sending_to: seen))
          })

        // Assert
        actual_value
        |> receive_message(seen, within: 1000)
        |> be_ok()
        |> extract_answer_description()
        |> extract_description_columns()
        |> extract_type_modifiers()
        |> be_equal([24])
        |> or_fail_with("Expected the modifier of a varchar(20)")
      }),
      it("an answer gives the type of each parameter", fn(pools) {
        // Arrange
        let seen = new_subject()

        // Act
        let actual_value =
          pools
          |> should
          |> run_on_pool(fn(connection) {
            query("SELECT $1::int4")
            |> parameter(int, 7)
            |> affected(watched(connection, sending_to: seen))
          })

        // Assert
        actual_value
        |> receive_message(seen, within: 1000)
        |> be_ok()
        |> extract_answer_description()
        |> extract_parameter_type_ids()
        |> be_equal([23])
        |> or_fail_with("Expected an int4 parameter")
      }),
      it("an answer gives the schema and the name of a base type", fn(pools) {
        // Arrange
        let seen = new_subject()

        // Act
        let actual_value =
          pools
          |> should
          |> run_on_pool(fn(connection) {
            query("SELECT 1::int4")
            |> affected(watched(connection, sending_to: seen))
          })

        // Assert
        actual_value
        |> receive_message(seen, within: 1000)
        |> be_ok()
        |> extract_answer_types()
        |> contain(TypeDescription(
          id: 23,
          schema: "pg_catalog",
          name: "int4",
          kind: Base,
        ))
        |> or_fail_with("Expected the type int4")
      }),
      it("an answer gives the element type of an array column", fn(pools) {
        // Arrange
        let seen = new_subject()

        // Act
        let actual_value =
          pools
          |> should
          |> run_on_pool(fn(connection) {
            query("SELECT ARRAY[1]::int4[]")
            |> affected(watched(connection, sending_to: seen))
          })

        // Assert
        actual_value
        |> receive_message(seen, within: 1000)
        |> be_ok()
        |> extract_answer_types()
        |> find_type_named("_int4")
        |> extract_type_kind()
        |> be_equal(Array(element_type_id: 23))
        |> or_fail_with("Expected an array of int4")
      }),
      it("an answer gives the element type of a range column", fn(pools) {
        // Arrange
        let seen = new_subject()

        // Act
        let actual_value =
          pools
          |> should
          |> run_on_pool(fn(connection) {
            query("SELECT int4range(1, 3)")
            |> affected(watched(connection, sending_to: seen))
          })

        // Assert
        actual_value
        |> receive_message(seen, within: 1000)
        |> be_ok()
        |> extract_answer_types()
        |> find_type_named("int4range")
        |> extract_type_kind()
        |> be_equal(Range(element_type_id: 23))
        |> or_fail_with("Expected a range of int4")
      }),
      it("an answer gives the range type of a multirange column", fn(pools) {
        // Arrange
        let seen = new_subject()

        // Act
        let actual_value =
          pools
          |> should
          |> run_on_pool(fn(connection) {
            query("SELECT int4multirange(int4range(1, 3))")
            |> affected(watched(connection, sending_to: seen))
          })

        // Assert
        actual_value
        |> receive_message(seen, within: 1000)
        |> be_ok()
        |> extract_answer_types()
        |> find_type_named("int4multirange")
        |> extract_type_kind()
        |> be_equal(Multirange(range_type_id: 3904))
        |> or_fail_with("Expected a multirange of int4range")
      }),
      it("an answer gives the base type of a domain inside a column", fn(pools) {
        // Arrange
        let seen = new_subject()

        // Act
        let actual_value =
          pools
          |> should
          |> run_on_pool(fn(connection) {
            query("SELECT ARRAY[1::information_schema.cardinal_number]")
            |> affected(watched(connection, sending_to: seen))
          })

        // Assert
        actual_value
        |> receive_message(seen, within: 1000)
        |> be_ok()
        |> extract_answer_types()
        |> find_type_named("cardinal_number")
        |> extract_type_kind()
        |> be_equal(Domain(base_type_id: 23))
        |> or_fail_with("Expected a domain over int4")
      }),
      it("an answer gives the labels of an enum column", fn(pools) {
        // Arrange
        let seen = new_subject()

        // Act
        let actual_value =
          pools
          |> should
          |> run_on_pool(
            run_with_connection(_, run: fn(held) {
              use Nil <- try(run_sql(
                "CREATE TYPE pg_temp.weather AS ENUM ('sunny', 'rainy')",
                held,
              ))
              query("SELECT 'rainy'::pg_temp.weather")
              |> affected(watched(held, sending_to: seen))
            }),
          )

        // Assert
        actual_value
        |> receive_message(seen, within: 1000)
        |> be_ok()
        |> extract_answer_types()
        |> find_type_named("weather")
        |> extract_type_kind()
        |> be_equal(Enum(labels: ["sunny", "rainy"]))
        |> or_fail_with("Expected the labels in the order of the type")
      }),
      it("an answer gives the fields of a composite column", fn(pools) {
        // Arrange
        let seen = new_subject()

        // Act
        let actual_value =
          pools
          |> should
          |> run_in_rolled_back_transaction(fn(held) {
            use Nil <- try(run_sql(
              "CREATE TYPE pg_temp.place AS (street text, number int4)",
              held,
            ))
            query("SELECT ROW('Main St', 1)::pg_temp.place")
            |> affected(watched(held, sending_to: seen))
          })

        // Assert
        actual_value
        |> receive_message(seen, within: 1000)
        |> be_ok()
        |> extract_answer_types()
        |> find_type_named("place")
        |> extract_type_kind()
        |> be_equal(Composite(fields: [#("street", 25), #("number", 23)]))
        |> or_fail_with("Expected the fields of the composite in order")
      }),
      it("an answer gives a pseudo-type column", fn(pools) {
        // Arrange
        let seen = new_subject()

        // Act
        let actual_value =
          pools
          |> should
          |> run_on_pool(fn(connection) {
            query("SELECT pg_sleep(0)")
            |> affected(watched(connection, sending_to: seen))
          })

        // Assert
        actual_value
        |> receive_message(seen, within: 1000)
        |> be_ok()
        |> extract_answer_types()
        |> find_type_named("void")
        |> extract_type_kind()
        |> be_equal(Pseudo)
        |> or_fail_with("Expected the pseudo-type void")
      }),
    ]),
  ])
}
