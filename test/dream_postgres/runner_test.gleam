//// Integration tests of public query runners over a PostgreSQL session.
//// Each proxy observes a real login before emulating a database reply.

import dream_errors.{NotFound}
import dream_postgres/codec.{int}
import dream_postgres/error.{
  ColumnCountMismatch, DecodeFailed, NoRows, ParameterCountMismatch,
  PostgresError, QueryTimeout, StatementChangedDuringRun, TooManyRows,
}
import fixtures/postgres_failure.{run_refused_query}

import dream_postgres/query.{
  affected, all, get_statement_sql, load_optional_row, named, one, parameter,
  query,
}
import dream_postgres/raw.{Binary, ParameterDescription, StatementDescription}
import dream_postgres/row.{single}
import dream_test/matchers.{
  be_equal, be_error, be_none, be_ok, be_some, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/column_description.{new}
import fixtures/posts.{cells, reader, statement}
import fixtures/query_peer.{
  cancel_request, check_bind, describe_statement, read_command_formats,
  reject_stale_binding, returning, run_named, run_script,
}
import gleam/option.{None, Some}

pub fn tests() -> TestSuite {
  describe("runners on a loopback session", [
    it("reads every row", fn() {
      // Arrange
      let steps =
        returning(statement(), [
          cells(1, "First"),
          cells(2, "Second"),
        ])

      // Act
      let found = run_script(steps, all(posts.query(), reader(), _))

      // Assert
      found
      |> should
      |> be_ok()
      |> be_ok()
      |> be_equal([#(1, "First"), #(2, "Second")])
      |> or_fail_with("Expected the posts First and Second")
    }),
    it("sends the written parameters and the formats of the reader", fn() {
      // Arrange
      let steps = [
        describe_statement(statement()),
        check_bind(<<1:16, 1:16, 1:16, 4:32, 7:32, 2:16, 1:16, 1:16>>, [
          cells(1, "First"),
        ]),
      ]

      // Act
      let found = run_script(steps, all(posts.query(), reader(), _))

      // Assert
      found
      |> should
      |> be_ok()
      |> be_ok()
      |> be_equal([#(1, "First")])
      |> or_fail_with(
        "Expected the post First for the int4 parameter 7 and two binary columns",
      )
    }),
    it("gives the name of the query to the prepare and the run", fn() {
      // Arrange
      let steps = returning(statement(), [cells(1, "First")])

      // Act
      let found =
        run_named(steps, all(posts.query() |> named("post.find"), reader(), _))

      // Assert
      found
      |> should
      |> be_ok()
      |> be_equal(#(Ok([#(1, "First")]), ["post.find", "post.find"]))
      |> or_fail_with("Expected the post First for the query named post.find")
    }),
    it("reads the one row", fn() {
      // Arrange
      let steps = returning(statement(), [cells(1, "First")])

      // Act
      let found = run_script(steps, one(posts.query(), reader(), _))

      // Assert
      found
      |> should
      |> be_ok()
      |> be_ok()
      |> be_equal(#(1, "First"))
      |> or_fail_with("Expected the post First")
    }),
    it("gives NotFound with the query's name when one finds no row", fn() {
      // Arrange
      let subject = posts.query() |> named("post.find")
      let steps = returning(statement(), [])

      // Act
      let found = run_script(steps, one(subject, reader(), _))

      // Assert
      found
      |> should
      |> be_ok()
      |> be_error()
      |> be_equal(NotFound(
        "post.find: the query returned no row",
        PostgresError(
          query_name: Some("post.find"),
          sql: Some(get_statement_sql(subject)),
          reason: NoRows,
        ),
      ))
      |> or_fail_with("Expected NotFound with the name post.find")
    }),
    it("gives None when maybe_one finds no row", fn() {
      // Arrange
      let steps = returning(statement(), [])

      // Act
      let found =
        run_script(steps, load_optional_row(posts.query(), reader(), _))

      // Assert
      found
      |> should
      |> be_ok()
      |> be_ok()
      |> be_none()
      |> or_fail_with("Expected None for no row")
    }),
    it("gives the row when maybe_one finds one", fn() {
      // Arrange
      let steps = returning(statement(), [cells(1, "First")])

      // Act
      let found =
        run_script(steps, load_optional_row(posts.query(), reader(), _))

      // Assert
      found
      |> should
      |> be_ok()
      |> be_ok()
      |> be_some()
      |> be_equal(#(1, "First"))
      |> or_fail_with("Expected Some of the post First")
    }),
    it("refuses more than one row for maybe_one", fn() {
      // Arrange
      let steps =
        returning(statement(), [
          cells(1, "First"),
          cells(2, "Second"),
        ])

      // Act
      let found =
        run_script(steps, load_optional_row(posts.query(), reader(), _))

      // Assert
      found
      |> should
      |> be_ok()
      |> be_error()
      |> be_equal(
        run_refused_query(PostgresError(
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
        query("UPDATE posts SET title = title WHERE user_id = $1")
        |> parameter(int, 7)
      let steps =
        returning(
          StatementDescription(
            parameters: [ParameterDescription(23)],
            columns: [],
          ),
          [[], [], []],
        )

      // Act
      let found = run_script(steps, affected(subject, _))

      // Assert
      found
      |> should
      |> be_ok()
      |> be_ok()
      |> be_equal(3)
      |> or_fail_with("Expected the row count 3")
    }),
    it(
      "asks for text for each column of a command, and describes every part of each type",
      fn() {
        // Act
        let found = read_command_formats()
        // Assert
        found
        |> should
        |> be_ok()
        |> be_equal(#(1, <<0:16, 0:16, 5:16, 0:16, 0:16, 0:16, 0:16, 0:16>>))
        |> or_fail_with("Expected one row with five text result formats")
      },
    ),

    it("gives the failure of the prepare", fn() {
      // Arrange
      let steps = [cancel_request(80)]

      // Act
      let found = run_script(steps, all(posts.query(), reader(), _))

      // Assert
      found
      |> should
      |> be_ok()
      |> be_error()
      |> be_equal(
        run_refused_query(PostgresError(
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
      let subject = query("SELECT 1")
      let steps = [
        describe_statement(
          StatementDescription(parameters: [], columns: [new("x", 90_099)]),
        ),
        cancel_request(80),
      ]

      // Act
      let found = run_script(steps, all(subject, single(int), _))

      // Assert
      found
      |> should
      |> be_ok()
      |> be_error()
      |> be_equal(
        run_refused_query(PostgresError(
          query_name: None,
          sql: Some("SELECT 1"),
          reason: QueryTimeout(stopped_on_server: True),
        )),
      )
      |> or_fail_with(
        "Expected the QueryTimeout(stopped_on_server: True) of the description of type 90099",
      )
    }),
    it("refuses parameters that do not fit the statement, before the run", fn() {
      // Arrange
      let subject = query(posts.sql())
      let steps = [describe_statement(statement())]

      // Act
      let found = run_script(steps, all(subject, reader(), _))

      // Assert
      found
      |> should
      |> be_ok()
      |> be_error()
      |> be_equal(
        run_refused_query(PostgresError(
          query_name: None,
          sql: Some(posts.sql()),
          reason: ParameterCountMismatch(expected: 1, got: 0),
        )),
      )
      |> or_fail_with("Expected a count mismatch of 1 expected and 0 given")
    }),
    it("refuses a reader that does not fit the statement, before the run", fn() {
      // Arrange
      let steps = [describe_statement(statement())]

      // Act
      let found = run_script(steps, all(posts.query(), single(int), _))

      // Assert
      found
      |> should
      |> be_ok()
      |> be_error()
      |> be_equal(
        run_refused_query(PostgresError(
          query_name: None,
          sql: Some(posts.sql()),
          reason: ColumnCountMismatch(expected: 1, got: 2),
        )),
      )
      |> or_fail_with("Expected a count mismatch of 1 read and 2 columns")
    }),
    it("gives the failure of the run", fn() {
      // Arrange
      let steps = [describe_statement(statement()), cancel_request(66)]

      // Act
      let found = run_script(steps, all(posts.query(), reader(), _))

      // Assert
      found
      |> should
      |> be_ok()
      |> be_error()
      |> be_equal(
        run_refused_query(PostgresError(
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
      let steps = [
        describe_statement(
          StatementDescription(parameters: [ParameterDescription(23)], columns: [
            new("id", 23),
          ]),
        ),
        reject_stale_binding(<<1:16, 1:16, 1:16, 4:32, 7:32, 1:16, 1:16>>),
        describe_statement(changed_statement),
        check_bind(<<1:16, 1:16, 1:16, 8:32, 7:64, 1:16, 1:16>>, [
          [Binary(<<1:32>>)],
        ]),
      ]

      // Act
      let found = run_script(steps, all(posts.query(), single(int), _))

      // Assert
      found
      |> should
      |> be_ok()
      |> be_ok()
      |> be_equal([1])
      |> or_fail_with("Expected the row 1 from the run with the int8 parameter")
    }),
    it("asks for a retry when the statement changes two times", fn() {
      // Arrange
      let steps = [
        describe_statement(statement()),
        reject_stale_binding(<<1:16, 1:16, 1:16, 4:32, 7:32, 2:16, 1:16, 1:16>>),
        describe_statement(
          StatementDescription(..statement(), parameters: [
            ParameterDescription(20),
          ]),
        ),
        reject_stale_binding(<<1:16, 1:16, 1:16, 8:32, 7:64, 2:16, 1:16, 1:16>>),
        describe_statement(statement()),
      ]

      // Act
      let found = run_script(steps, all(posts.query(), reader(), _))

      // Assert
      found
      |> should
      |> be_ok()
      |> be_error()
      |> be_equal(
        run_refused_query(PostgresError(
          query_name: None,
          sql: Some(posts.sql()),
          reason: StatementChangedDuringRun,
        )),
      )
      |> or_fail_with("Expected StatementChangedDuringRun after two changes")
    }),
    it("gives the failure of a row read", fn() {
      // Arrange
      let steps =
        returning(statement(), [
          [Binary(<<1>>), Binary(<<"x":utf8>>)],
        ])

      // Act
      let found = run_script(steps, all(posts.query(), reader(), _))

      // Assert
      found
      |> should
      |> be_ok()
      |> be_error()
      |> be_equal(
        run_refused_query(PostgresError(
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
