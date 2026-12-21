//// The runners against a fake executor: the prepare, the checks, the run
//// and the read of the rows.

import dream_errors.{NotFound}
import dream_postgres/codec.{codec_to_hidden, int}
import dream_postgres/error.{
  ColumnCountMismatch, DecodeFailed, NoRows, ParameterCountMismatch,
  PostgresError, QueryTimeout, StatementChangedDuringRun, TooManyRows,
  postgres_error_to_dream_error,
}
import dream_postgres/internal/driver/message.{BinaryFormat, TextFormat}
import dream_postgres/internal/query/definition.{named, parameter}
import dream_postgres/internal/query/runner.{
  DatabaseLayer, RunFailed, StatementChanged, affected, all, load_optional_row,
  one,
}
import dream_postgres/raw.{Binary, ParameterDescription, StatementDescription}
import dream_postgres/row.{row_to_hidden, single}
import dream_test/matchers.{
  be_equal, be_error, be_none, be_ok, be_some, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/column_description.{new}
import fixtures/fake_executor.{
  failing_for_parameters, failing_prepare, failing_run, returning, returning_for,
  returning_for_name,
}
import fixtures/posts.{cells, reader, statement}
import gleam/option.{None, Some}

pub fn tests() -> TestSuite {
  describe("runners", [
    it("reads every row", fn() {
      // Arrange
      let executor =
        returning(statement(), [
          cells(1, "First"),
          cells(2, "Second"),
        ])

      // Act
      let found =
        all(posts.query(), row_to_hidden(reader()), DatabaseLayer(executor), [])

      // Assert
      found
      |> should
      |> be_ok()
      |> be_equal([#(1, "First"), #(2, "Second")])
      |> or_fail_with("Expected the posts First and Second")
    }),
    it("sends the written parameters and the formats of the reader", fn() {
      // Arrange
      let executor =
        returning_for(
          statement(),
          [Binary(<<7:size(32)>>)],
          [BinaryFormat, BinaryFormat],
          [cells(1, "First")],
        )

      // Act
      let found =
        all(posts.query(), row_to_hidden(reader()), DatabaseLayer(executor), [])

      // Assert
      found
      |> should
      |> be_ok()
      |> be_equal([#(1, "First")])
      |> or_fail_with(
        "Expected the post First for the int4 parameter 7 and two binary columns",
      )
    }),
    it("gives the name of the query to the prepare and the run", fn() {
      // Arrange
      let executor =
        returning_for_name(statement(), Some("post.find"), [
          cells(1, "First"),
        ])

      // Act
      let found =
        all(
          posts.query() |> named("post.find"),
          row_to_hidden(reader()),
          DatabaseLayer(executor),
          [],
        )

      // Assert
      found
      |> should
      |> be_ok()
      |> be_equal([#(1, "First")])
      |> or_fail_with("Expected the post First for the query named post.find")
    }),
    it("reads the one row", fn() {
      // Arrange
      let executor = returning(statement(), [cells(1, "First")])

      // Act
      let found =
        one(posts.query(), row_to_hidden(reader()), DatabaseLayer(executor), [])

      // Assert
      found
      |> should
      |> be_ok()
      |> be_equal(#(1, "First"))
      |> or_fail_with("Expected the post First")
    }),
    it("gives NotFound with the query's name when one finds no row", fn() {
      // Arrange
      let subject = posts.query() |> named("post.find")
      let executor = returning(statement(), [])

      // Act
      let found =
        one(subject, row_to_hidden(reader()), DatabaseLayer(executor), [])

      // Assert
      found
      |> should
      |> be_error()
      |> be_equal(NotFound(
        "post.find: the query returned no row",
        PostgresError(
          query_name: Some("post.find"),
          sql: Some(definition.sql(subject)),
          reason: NoRows,
        ),
      ))
      |> or_fail_with("Expected NotFound with the name post.find")
    }),
    it("gives None when maybe_one finds no row", fn() {
      // Arrange
      let executor = returning(statement(), [])

      // Act
      let found =
        load_optional_row(
          posts.query(),
          row_to_hidden(reader()),
          DatabaseLayer(executor),
          [],
        )

      // Assert
      found
      |> should
      |> be_ok()
      |> be_none()
      |> or_fail_with("Expected None for no row")
    }),
    it("gives the row when maybe_one finds one", fn() {
      // Arrange
      let executor = returning(statement(), [cells(1, "First")])

      // Act
      let found =
        load_optional_row(
          posts.query(),
          row_to_hidden(reader()),
          DatabaseLayer(executor),
          [],
        )

      // Assert
      found
      |> should
      |> be_ok()
      |> be_some()
      |> be_equal(#(1, "First"))
      |> or_fail_with("Expected Some of the post First")
    }),
    it("refuses more than one row for maybe_one", fn() {
      // Arrange
      let executor =
        returning(statement(), [
          cells(1, "First"),
          cells(2, "Second"),
        ])

      // Act
      let found =
        load_optional_row(
          posts.query(),
          row_to_hidden(reader()),
          DatabaseLayer(executor),
          [],
        )

      // Assert
      found
      |> should
      |> be_error()
      |> be_equal(
        postgres_error_to_dream_error(PostgresError(
          query_name: None,
          sql: Some(posts.sql()),
          reason: TooManyRows(2),
        )),
      )
      |> or_fail_with("Expected TooManyRows(2) for two rows")
    }),
    it("gives the row count of a command", fn() {
      // Arrange
      let subject =
        definition.query("UPDATE posts SET title = title WHERE user_id = $1")
        |> parameter(codec_to_hidden(int), 7)
      let executor =
        returning(
          StatementDescription(
            parameters: [ParameterDescription(23)],
            columns: [],
          ),
          [[], [], []],
        )

      // Act
      let found = affected(subject, DatabaseLayer(executor), [])

      // Assert
      found
      |> should
      |> be_ok()
      |> be_equal(3)
      |> or_fail_with("Expected the row count 3")
    }),
    it(
      "asks for text for each column of a command, and describes every part of each type",
      fn() {
        // Arrange
        let subject = definition.query("SELECT ...")
        let executor =
          returning_for(
            StatementDescription(parameters: [], columns: [
              new("numbers", 1007),
              new("amount", 90_005),
              new("span", 4451),
              new("pair", 90_301),
              new("id", 23),
            ]),
            [],
            [TextFormat, TextFormat, TextFormat, TextFormat, TextFormat],
            [[]],
          )

        // Act
        let found = affected(subject, DatabaseLayer(executor), [])

        // Assert
        found
        |> should
        |> be_ok()
        |> be_equal(1)
        |> or_fail_with(
          "Expected the row count 1 for the text format of all five columns",
        )
      },
    ),
    it("gives the failure of the prepare", fn() {
      // Arrange
      let executor = failing_prepare(QueryTimeout(stopped_on_server: True))

      // Act
      let found =
        all(posts.query(), row_to_hidden(reader()), DatabaseLayer(executor), [])

      // Assert
      found
      |> should
      |> be_error()
      |> be_equal(
        postgres_error_to_dream_error(PostgresError(
          query_name: None,
          sql: Some(posts.sql()),
          reason: QueryTimeout(stopped_on_server: True),
        )),
      )
      |> or_fail_with(
        "Expected the QueryTimeout(stopped_on_server: True) of the prepare",
      )
    }),
    it("gives the failure of a type description", fn() {
      // Arrange
      let subject = definition.query("SELECT 1")
      let executor =
        returning(
          StatementDescription(parameters: [], columns: [
            new("x", 999),
          ]),
          [],
        )

      // Act
      let found =
        all(subject, row_to_hidden(single(int)), DatabaseLayer(executor), [])

      // Assert
      found
      |> should
      |> be_error()
      |> be_equal(
        postgres_error_to_dream_error(PostgresError(
          query_name: None,
          sql: Some("SELECT 1"),
          reason: QueryTimeout(stopped_on_server: True),
        )),
      )
      |> or_fail_with(
        "Expected the QueryTimeout(stopped_on_server: True) of the description of type 999",
      )
    }),
    it("refuses parameters that do not fit the statement, before the run", fn() {
      // Arrange
      let subject = definition.query(posts.sql())
      let executor = returning(statement(), [cells(1, "First")])

      // Act
      let found =
        all(subject, row_to_hidden(reader()), DatabaseLayer(executor), [])

      // Assert
      found
      |> should
      |> be_error()
      |> be_equal(
        postgres_error_to_dream_error(PostgresError(
          query_name: None,
          sql: Some(posts.sql()),
          reason: ParameterCountMismatch(expected: 1, got: 0),
        )),
      )
      |> or_fail_with("Expected a count mismatch of 1 expected and 0 given")
    }),
    it("refuses a reader that does not fit the statement, before the run", fn() {
      // Arrange
      let executor = returning(statement(), [cells(1, "First")])

      // Act
      let found =
        all(
          posts.query(),
          row_to_hidden(single(int)),
          DatabaseLayer(executor),
          [],
        )

      // Assert
      found
      |> should
      |> be_error()
      |> be_equal(
        postgres_error_to_dream_error(PostgresError(
          query_name: None,
          sql: Some(posts.sql()),
          reason: ColumnCountMismatch(expected: 1, got: 2),
        )),
      )
      |> or_fail_with("Expected a count mismatch of 1 read and 2 columns")
    }),
    it("gives the failure of the run", fn() {
      // Arrange
      let executor =
        failing_run(
          statement(),
          RunFailed(QueryTimeout(stopped_on_server: True)),
        )

      // Act
      let found =
        all(posts.query(), row_to_hidden(reader()), DatabaseLayer(executor), [])

      // Assert
      found
      |> should
      |> be_error()
      |> be_equal(
        postgres_error_to_dream_error(PostgresError(
          query_name: None,
          sql: Some(posts.sql()),
          reason: QueryTimeout(stopped_on_server: True),
        )),
      )
      |> or_fail_with(
        "Expected the QueryTimeout(stopped_on_server: True) of the run",
      )
    }),
    it("runs again with the changed description", fn() {
      // Arrange
      let changed_statement =
        StatementDescription(parameters: [ParameterDescription(20)], columns: [
          new("id", 23),
        ])
      let executor =
        failing_for_parameters(
          StatementDescription(parameters: [ParameterDescription(23)], columns: [
            new("id", 23),
          ]),
          [Binary(<<7:size(32)>>)],
          StatementChanged(changed_statement),
          [[Binary(<<1:size(32)>>)]],
        )

      // Act
      let found =
        all(
          posts.query(),
          row_to_hidden(single(int)),
          DatabaseLayer(executor),
          [],
        )

      // Assert
      found
      |> should
      |> be_ok()
      |> be_equal([1])
      |> or_fail_with("Expected the row 1 from the run with the int8 parameter")
    }),
    it("asks for a retry when the statement changes two times", fn() {
      // Arrange
      let executor = failing_run(statement(), StatementChanged(statement()))

      // Act
      let found =
        all(posts.query(), row_to_hidden(reader()), DatabaseLayer(executor), [])

      // Assert
      found
      |> should
      |> be_error()
      |> be_equal(
        postgres_error_to_dream_error(PostgresError(
          query_name: None,
          sql: Some(posts.sql()),
          reason: StatementChangedDuringRun,
        )),
      )
      |> or_fail_with("Expected StatementChangedDuringRun after two changes")
    }),
    it("gives the failure of a row read", fn() {
      // Arrange
      let executor =
        returning(statement(), [
          [Binary(<<1>>), Binary(<<"x":utf8>>)],
        ])

      // Act
      let found =
        all(posts.query(), row_to_hidden(reader()), DatabaseLayer(executor), [])

      // Assert
      found
      |> should
      |> be_error()
      |> be_equal(
        postgres_error_to_dream_error(PostgresError(
          query_name: None,
          sql: Some(posts.sql()),
          reason: DecodeFailed(
            position: 1,
            name: "id",
            reason: "1 bytes are not a int4 value",
          ),
        )),
      )
      |> or_fail_with("Expected DecodeFailed for 1 byte of the int4 id")
    }),
  ])
}
