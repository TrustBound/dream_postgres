//// The secrets of a config, on text and on the rows of answers, with no
//// database.

import dream_postgres/codec.{int}
import dream_postgres/error.{SecretColumnNotReplaced}
import dream_postgres/internal/recorder/secrets.{
  apply_column_replacements, apply_text_replacements, column, secrets,
}
import dream_postgres/pool.{create_named_connection, create_pool_name}
import dream_postgres/query.{one, query}
import dream_postgres/raw.{Binary, Null, StatementDescription}
import dream_postgres/row.{single}
import dream_test/context.{setup}
import dream_test/matchers.{be_equal, be_error, contain, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit
import dream_test/unit_context.{before_all, group}
import driver/test_tracer.{install_test_tracer, record_spans_here, spans_now}
import fixtures/column_description.{new}
import fixtures/normalize_inputs.{type_named}
import fixtures/server_pools.{choose_version, start, stop}
import fixtures/server_versions.{all, group_name}
import gleam/list.{map}
import gleam/option.{None, Some}
import matchers/extract_span_attributes.{extract_span_attributes}
import matchers/have_cause.{have_cause}
import matchers/have_sql.{have_sql}
import matchers/run_on_configured_pool.{run_on_configured_pool}
import snippets/app_config.{app_config}

/// The secrets tests, with no database.
pub fn unit_tests() -> TestSuite {
  unit.describe("secrets", [
    unit.it("an error of a name that no pool has keeps no SQL", fn() {
      // Act
      let actual_value =
        query("SELECT 'sk_live_1'")
        |> one(
          single(codec.text),
          create_named_connection(create_pool_name("no_pool")),
        )

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_cause()
      |> have_sql()
      |> be_equal(None)
      |> or_fail_with("Expected no SQL, because the secrets are not known")
    }),
    unit.it("replace_text replaces each secret text in order", fn() {
      // Act
      let actual_value =
        secrets()
        |> secrets.text("sk_live_", with: "sk_test_")
        |> secrets.text("sk_test_1", with: "one")
        |> apply_text_replacements("SELECT 'sk_live_1', 'sk_live_2'")

      // Assert
      actual_value
      |> should
      |> be_equal("SELECT 'one', 'sk_test_2'")
      |> or_fail_with("Expected both texts replaced in order")
    }),
    unit.it("replace_columns replaces the value of a secret column", fn() {
      // Act
      let actual_value =
        secrets()
        |> column("token", codec.text, with: "token-redacted")
        |> apply_column_replacements(
          StatementDescription(parameters: [], columns: [
            new("id", 1),
            new("token", 1),
          ]),
          [type_named("text")],
          [[Binary(<<"7":utf8>>), Binary(<<"sk_live_abc":utf8>>)]],
        )

      // Assert
      actual_value
      |> should
      |> be_equal(
        Ok([[Binary(<<"7":utf8>>), Binary(<<"token-redacted":utf8>>)]]),
      )
      |> or_fail_with("Expected only the token replaced")
    }),
    unit.it("replace_columns leaves a NULL of a secret column", fn() {
      // Act
      let actual_value =
        secrets()
        |> column("token", codec.text, with: "token-redacted")
        |> apply_column_replacements(
          StatementDescription(parameters: [], columns: [
            new("token", 1),
          ]),
          [type_named("text")],
          [[Null]],
        )

      // Assert
      actual_value
      |> should
      |> be_equal(Ok([[Null]]))
      |> or_fail_with("Expected the NULL as it was")
    }),
    unit.it("replace_columns refuses a codec that does not take the type", fn() {
      // Act
      let actual_value =
        secrets()
        |> column("token", int, with: 1)
        |> apply_column_replacements(
          StatementDescription(parameters: [], columns: [
            new("token", 1),
          ]),
          [type_named("text")],
          [],
        )

      // Assert
      actual_value
      |> should
      |> be_equal(
        Error(SecretColumnNotReplaced(
          column: "token",
          reason: "the codec int does not take the type text",
        )),
      )
      |> or_fail_with("Expected the codec refused")
    }),
    unit.it("replace_columns gives the reason a value cannot be written", fn() {
      // Act
      let actual_value =
        secrets()
        |> column("small", int, with: 100_000)
        |> apply_column_replacements(
          StatementDescription(parameters: [], columns: [
            new("small", 1),
          ]),
          [type_named("int2")],
          [],
        )

      // Assert
      actual_value
      |> should
      |> be_equal(
        Error(SecretColumnNotReplaced(
          column: "small",
          reason: "100000 is out of range for int2",
        )),
      )
      |> or_fail_with("Expected the value refused")
    }),
    unit.it(
      "replace_columns refuses a column whose type is not in the answer",
      fn() {
        // Act
        let actual_value =
          secrets()
          |> column("token", codec.text, with: "token-redacted")
          |> apply_column_replacements(
            StatementDescription(parameters: [], columns: [
              new("token", 2),
            ]),
            [type_named("text")],
            [],
          )

        // Assert
        actual_value
        |> should
        |> be_equal(
          Error(SecretColumnNotReplaced(
            column: "token",
            reason: "the answer has no type for the column",
          )),
        )
        |> or_fail_with("Expected the missing type")
      },
    ),
  ])
}

/// The secrets of a config in the errors and the spans of a pool, on
/// PostgreSQL 16 to 19.
pub fn tests() -> TestSuite {
  unit_context.describe(
    "secrets on PostgreSQL 16 to 19",
    setup(start, teardown: stop),
    map(all(), fn(version) {
      group(group_name(version), [
        before_all(choose_version(version)),
        unit_context.it(
          "the SQL of an error has the text secrets replaced",
          fn(pools) {
            // Act
            let actual_value =
              pools
              |> should
              |> run_on_configured_pool(app_config, fn(connection) {
                query("SELECT 'sk_live_1' +")
                |> one(single(codec.text), connection)
              })

            // Assert
            actual_value
            |> be_error()
            |> have_cause()
            |> have_sql()
            |> be_equal(Some("SELECT 'sk_test_1' +"))
            |> or_fail_with("Expected sk_test_ in the SQL of the error")
          },
        ),
        unit_context.it(
          "the span text of a statement has the text secrets replaced",
          fn(pools) {
            // Act
            let actual_value =
              pools
              |> should
              |> run_on_configured_pool(app_config, fn(connection) {
                install_test_tracer()
                record_spans_here()
                let _token =
                  query("SELECT 'sk_live_1'")
                  |> one(single(codec.text), connection)
                spans_now()
              })

            // Assert
            actual_value
            |> extract_span_attributes()
            |> contain(#("db.query.text", "/* billing */ SELECT 'sk_test_1'"))
            |> or_fail_with("Expected sk_test_ in db.query.text")
          },
        ),
        unit_context.it("the app still gets the real values", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_configured_pool(app_config, fn(connection) {
              query("SELECT 'sk_live_1' AS token")
              |> one(single(codec.text), connection)
            })

          // Assert
          actual_value
          |> be_equal(Ok("sk_live_1"))
          |> or_fail_with("Expected the live value")
        }),
      ])
    }),
  )
}
