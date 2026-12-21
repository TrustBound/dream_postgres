//// Proves the OpenTelemetry span of each statement: its name, its kind,
//// its attributes by the semantic conventions for PostgreSQL, its status
//// on a failure, and that no parameter value is ever recorded. A test
//// tracer records the spans of the test's own process only.

import dream_test/context.{setup}
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite, group}
import dream_test/unit
import dream_test/unit_context.{describe, it}
import driver/servers.{database}
import driver/test_tracer.{RecordedSpan, install_test_tracer}
import fixtures/traced_pool.{type Observed, read_pool_spans}
import fixtures/traced_queries.{
  count_entries, read_command, read_copy, read_empty_tag, read_export,
  read_failed_copy, read_following, read_insert, read_parameter,
  read_prepare_warning, read_prepared, read_refused, read_simple, read_target,
}
import gleam/option.{None, Some}
import matchers/extract_span_attribute.{extract_span_attribute}
import matchers/extract_span_name.{extract_span_name}

const port = "5441"

/// A statement that raises one warning, of the default code 01000.
const warning_sql = "DO $$BEGIN RAISE WARNING 'late'; END$$"

/// A statement that raises the warnings 01003 and 01004, then a notice of
/// the code 00000.
const several_warnings_sql =
  "DO $$BEGIN RAISE WARNING 'first' USING ERRCODE = '01003'; RAISE WARNING 'second' USING ERRCODE = '01004'; RAISE NOTICE 'plain'; END$$"

/// A statement that raises a warning, then fails.
const warns_then_fails_sql =
  "DO $$BEGIN RAISE WARNING 'disk almost full'; RAISE EXCEPTION 'boom'; END$$"

/// A statement that raises a notice of the code 00000 only.
const notice_sql = "DO $$BEGIN RAISE NOTICE 'plain'; END$$"

/// The tests of the spans of statements.
pub fn tests() -> TestSuite {
  install_test_tracer()
  group("the span of a statement", [
    statement_tests(),
    copy_tests(),
    prepare_warning_tests(),
    span_tests(),
    fixed_statement_tests(),
  ])
}

fn fixed_statement_tests() -> TestSuite {
  describe(
    "of the driver's own statements",
    setup(setup: read_pool_spans, teardown: fn(_observed) { Ok(Nil) }),
    [
      it(
        "leaves only the caller's statement with a span",
        fn(outcome: Observed) {
          // Act
          let actual_value = outcome.spans

          // Assert
          actual_value
          |> should
          |> be_equal([
            RecordedSpan(
              database,
              "client",
              [
                #("db.namespace", database),
                #("db.query.text", "SELECT 1"),
                #("db.system.name", "postgresql"),
                #("server.address", "localhost"),
                #("server.port", outcome.port),
              ],
              False,
            ),
            RecordedSpan(
              name: "SELECT " <> database,
              kind: "client",
              attributes: [
                #("db.namespace", database),
                #("db.operation.name", "SELECT"),
                #("db.query.text", "SELECT 1"),
                #("db.system.name", "postgresql"),
                #("server.address", "localhost"),
                #("server.port", outcome.port),
              ],
              failed: False,
            ),
          ])
          |> or_fail_with(
            "Expected exactly the prepare and execution of the application SELECT",
          )
        },
      ),
    ],
  )
}

fn statement_tests() -> TestSuite {
  unit.describe("of a statement", [
    unit.it("is named after the statement's name", fn() {
      // Act
      let actual_value = read_parameter("greeting.read", "hello")

      // Assert
      actual_value
      |> should
      |> be_equal(
        Ok(RecordedSpan(
          name: "greeting.read",
          kind: "client",
          attributes: [
            #("db.namespace", database),
            #("db.operation.name", "SELECT"),
            #("db.query.summary", "greeting.read"),
            #("db.query.text", "SELECT $1::text"),
            #("db.system.name", "postgresql"),
            #("server.address", "localhost"),
            #("server.port", port),
          ],
          failed: False,
        )),
      )
      |> or_fail_with("Expected the span of the named statement")
    }),
    unit.it("records a warning's code as its status code and stays OK", fn() {
      // Act
      let actual_value = read_command(warning_sql)

      // Assert
      actual_value
      |> should
      |> be_equal(
        Ok(RecordedSpan(
          name: "DO " <> database,
          kind: "client",
          attributes: [
            #("db.namespace", database),
            #("db.operation.name", "DO"),
            #("db.query.text", warning_sql),
            #("db.response.status_code", "01000"),
            #("db.system.name", "postgresql"),
            #("server.address", "localhost"),
            #("server.port", port),
          ],
          failed: False,
        )),
      )
      |> or_fail_with("Expected the code 01000 and no failure")
    }),
    unit.it("records the code of the last of several warnings", fn() {
      // Act
      let actual_value = read_command(several_warnings_sql)

      // Assert
      actual_value
      |> should
      |> be_ok
      |> extract_span_attribute(key: "db.response.status_code")
      |> be_equal(Some("01004"))
      |> or_fail_with("Expected the code of the last warning, 01004")
    }),
    unit.it("records no status code for a notice that is no warning", fn() {
      // Act
      let actual_value = read_command(notice_sql)

      // Assert
      actual_value
      |> should
      |> be_ok
      |> extract_span_attribute(key: "db.response.status_code")
      |> be_equal(None)
      |> or_fail_with("Expected no status code for the code 00000")
    }),
    unit.it(
      "records no warning of a failed statement on the next statement",
      fn() {
        // Act
        let actual_value = read_following(warns_then_fails_sql)

        // Assert
        actual_value
        |> should
        |> be_ok
        |> extract_span_attribute(key: "db.response.status_code")
        |> be_equal(None)
        |> or_fail_with("Expected no status code on the SELECT")
      },
    ),
    unit.it("records no parameter value", fn() {
      // Act
      let actual_value = read_parameter("", "a-secret-value")

      // Assert
      actual_value
      |> should
      |> be_equal(
        Ok(RecordedSpan(
          name: "SELECT " <> database,
          kind: "client",
          attributes: [
            #("db.namespace", database),
            #("db.operation.name", "SELECT"),
            #("db.query.text", "SELECT $1::text"),
            #("db.system.name", "postgresql"),
            #("server.address", "localhost"),
            #("server.port", port),
          ],
          failed: False,
        )),
      )
      |> or_fail_with("Expected no attribute with the parameter's value")
    }),
    unit.it(
      "of a simple query records no text, and the operation of its statement",
      fn() {
        // Act
        let actual_value = read_simple("SELECT 'a-literal'")

        // Assert
        actual_value
        |> should
        |> be_equal(
          Ok(RecordedSpan(
            name: "SELECT " <> database,
            kind: "client",
            attributes: [
              #("db.namespace", database),
              #("db.operation.name", "SELECT"),
              #("db.system.name", "postgresql"),
              #("server.address", "localhost"),
              #("server.port", port),
            ],
            failed: False,
          )),
        )
        |> or_fail_with("Expected the operation and no text")
      },
    ),
    unit.it("of a simple query of two statements records no operation", fn() {
      // Act
      let actual_value = read_simple("SELECT 1; SELECT 2")

      // Assert
      actual_value
      |> should
      |> be_equal(
        Ok(RecordedSpan(
          name: database,
          kind: "client",
          attributes: [
            #("db.namespace", database),
            #("db.system.name", "postgresql"),
            #("server.address", "localhost"),
            #("server.port", port),
          ],
          failed: False,
        )),
      )
      |> or_fail_with("Expected no operation for two statements")
    }),
    unit.it("of a prepare records the text and no operation", fn() {
      // Act
      let actual_value = read_prepared()

      // Assert
      actual_value
      |> should
      |> be_equal(
        Ok(RecordedSpan(
          name: database,
          kind: "client",
          attributes: [
            #("db.namespace", database),
            #("db.query.text", "SELECT $1::int"),
            #("db.system.name", "postgresql"),
            #("server.address", "localhost"),
            #("server.port", port),
          ],
          failed: False,
        )),
      )
      |> or_fail_with("Expected the span of the prepare")
    }),
    unit.it(
      "of a refused statement has its SQLSTATE and the status Error",
      fn() {
        // Act
        let actual_value = read_refused("SELECT * FROM no_such_table")

        // Assert
        actual_value
        |> should
        |> be_equal(
          Ok(RecordedSpan(
            name: database,
            kind: "client",
            attributes: [
              #("db.namespace", database),
              #("db.query.text", "SELECT * FROM no_such_table"),
              #("db.response.status_code", "42P01"),
              #("db.system.name", "postgresql"),
              #("error.type", "42P01"),
              #("server.address", "localhost"),
              #("server.port", port),
            ],
            failed: True,
          )),
        )
        |> or_fail_with("Expected the span of the refused statement")
      },
    ),
    unit.it("of a request that fails in the driver has the error's name", fn() {
      // Act
      let actual_value = read_refused("SELECT '\u{0000}'")

      // Assert
      actual_value
      |> should
      |> be_equal(
        Ok(RecordedSpan(
          name: database,
          kind: "client",
          attributes: [
            #("db.namespace", database),
            #("db.query.text", "SELECT '\u{0000}'"),
            #("db.system.name", "postgresql"),
            #("error.type", "PrepareUnencodable"),
            #("server.address", "localhost"),
            #("server.port", port),
          ],
          failed: True,
        )),
      )
      |> or_fail_with("Expected the span of the invalid request")
    }),
    unit.it("shares one prepared statement between two names of one text", fn() {
      // Act
      let actual_value = count_entries()

      // Assert
      actual_value
      |> should
      |> be_ok
      |> be_equal(1)
      |> or_fail_with("Expected one prepared statement for the two names")
    }),
  ])
}

/// A prepare whose answer comes from the proxy: a warning 01000, then the
/// answer of a statement with no parameter and no row.
fn prepare_warning_tests() -> TestSuite {
  unit.describe("of a prepare", [
    unit.it("records the warning code of its own notice", fn() {
      // Act
      let actual_value = read_prepare_warning()

      // Assert
      actual_value
      |> should
      |> be_ok
      |> extract_span_attribute(key: "db.response.status_code")
      |> be_equal(Some("01000"))
      |> or_fail_with("Expected the code 01000 on the span of the prepare")
    }),
  ])
}

fn copy_tests() -> TestSuite {
  unit.describe("of a COPY", [
    unit.it("records the warning code of its own notice", fn() {
      // Act
      let actual_value = read_export(False)

      // Assert
      actual_value
      |> should
      |> be_ok
      |> extract_span_attribute(key: "db.response.status_code")
      |> be_equal(Some("01000"))
      |> or_fail_with("Expected the code 01000 on the span of the COPY")
    }),
    unit.it("records no warning of a COPY on the next statement", fn() {
      // Act
      let actual_value = read_export(True)

      // Assert
      actual_value
      |> should
      |> be_ok
      |> extract_span_attribute(key: "db.response.status_code")
      |> be_equal(None)
      |> or_fail_with("Expected no status code on the SELECT")
    }),
    unit.it("of a COPY TO records the operation COPY", fn() {
      // Act
      let actual_value = read_copy()

      // Assert
      actual_value
      |> should
      |> be_equal(
        Ok(RecordedSpan(
          name: "COPY " <> database,
          kind: "client",
          attributes: [
            #("db.namespace", database),
            #("db.operation.name", "COPY"),
            #("db.query.text", "COPY (SELECT 1) TO STDOUT (FORMAT binary)"),
            #("db.system.name", "postgresql"),
            #("server.address", "localhost"),
            #("server.port", port),
          ],
          failed: False,
        )),
      )
      |> or_fail_with("Expected the span of the COPY TO")
    }),
    unit.it("of a COPY whose function failed has the error AppFailed", fn() {
      // Act
      let actual_value = read_failed_copy()

      // Assert
      actual_value
      |> should
      |> be_equal(
        Ok(RecordedSpan(
          name: database,
          kind: "client",
          attributes: [
            #("db.namespace", database),
            #(
              "db.query.text",
              "COPY \"traced_rows\" (\"x\") FROM STDIN (FORMAT binary)",
            ),
            #("db.system.name", "postgresql"),
            #("error.type", "AppFailed"),
            #("server.address", "localhost"),
            #("server.port", port),
          ],
          failed: True,
        )),
      )
      |> or_fail_with("Expected the span of the failed COPY")
    }),
  ])
}

fn span_tests() -> TestSuite {
  unit.describe("of a target", [
    unit.it("leaves out the default port", fn() {
      // Act
      let actual_value = read_target(True)

      // Assert
      actual_value
      |> should
      |> be_equal(
        Ok(RecordedSpan(
          name: "app_user",
          kind: "client",
          attributes: [
            #("db.namespace", "app_user"),
            #("db.system.name", "postgresql"),
            #("server.address", "127.0.0.1"),
          ],
          failed: False,
        )),
      )
      |> or_fail_with("Expected no server.port for 5432")
    }),
    unit.it("without a summary is named after its operation and target", fn() {
      // Act
      let actual_value = read_insert("")

      // Assert
      actual_value
      |> should
      |> be_ok
      |> extract_span_name
      |> be_equal("INSERT " <> database)
      |> or_fail_with("Expected the name INSERT app")
    }),
    unit.it("with a summary keeps the summary as its name", fn() {
      // Act
      let actual_value = read_insert("user.create")

      // Assert
      actual_value
      |> should
      |> be_ok
      |> extract_span_name
      |> be_equal("user.create")
      |> or_fail_with("Expected the summary as the name")
    }),
    unit.it("with an empty operation keeps its target as its name", fn() {
      // Act
      let actual_value = read_empty_tag()

      // Assert
      actual_value
      |> should
      |> be_ok
      |> extract_span_name
      |> be_equal(database)
      |> or_fail_with("Expected the target as the name")
    }),
    unit.it("names the user's database for an empty database", fn() {
      // Act
      let actual_value = read_target(False)

      // Assert
      actual_value
      |> should
      |> be_ok
      |> extract_span_attribute(key: "db.namespace")
      |> be_equal(Some("app_user"))
      |> or_fail_with("Expected the login user as the default database")
    }),
  ])
}
