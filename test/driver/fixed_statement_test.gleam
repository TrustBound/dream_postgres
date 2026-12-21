//// Tests for `dream_postgres/internal/driver/fixed_statement`: the exact bytes of
//// each statement of the closed set, in both protocols. So no value has a
//// zero byte, and each fits the length field. A new value of the module
//// joins both lists here.

import dream_postgres/internal/driver/fixed_statement.{
  built_in_types_load, format_query_message, get_prepare_and_run_messages,
  health_check, rollback, type_lookup,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/list.{map}

/// The text of the load of the built-in types, as the protocol must carry
/// it.
const built_in_types_text =
  "SELECT 'type', t.oid, NULL::float8, n.nspname::text, t.typname::text, t.typtype::text, t.typcategory::text, t.typelem::text, t.typbasetype::text, COALESCE(r.rngsubtype, 0)::text, COALESCE(m.rngtypid, 0)::text FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace LEFT JOIN pg_range r ON r.rngtypid = t.oid LEFT JOIN pg_range m ON m.rngmultitypid = t.oid WHERE t.oid < 16384 UNION ALL SELECT 'label', e.enumtypid, e.enumsortorder::float8, e.enumlabel::text, NULL, NULL, NULL, NULL, NULL, NULL, NULL FROM pg_enum e WHERE e.enumtypid < 16384 UNION ALL SELECT 'field', t.oid, a.attnum::float8, a.attname::text, a.atttypid::text, NULL, NULL, NULL, NULL, NULL, NULL FROM pg_type t JOIN pg_attribute a ON a.attrelid = t.typrelid WHERE t.typtype = 'c' AND a.attnum > 0 AND NOT a.attisdropped AND t.oid < 16384 ORDER BY 1, 2, 3"

/// The text of the lookup of one type, as the protocol must carry it.
const type_lookup_text =
  "WITH RECURSIVE parts(oid) AS (SELECT $1::oid UNION SELECT x.part FROM parts p JOIN pg_type t ON t.oid = p.oid CROSS JOIN LATERAL (SELECT t.typelem UNION ALL SELECT t.typbasetype UNION ALL SELECT r.rngsubtype FROM pg_range r WHERE r.rngtypid = t.oid UNION ALL SELECT m.rngtypid FROM pg_range m WHERE m.rngmultitypid = t.oid UNION ALL SELECT a.atttypid FROM pg_attribute a WHERE a.attrelid = t.typrelid AND t.typtype = 'c' AND a.attnum > 0 AND NOT a.attisdropped) AS x(part) WHERE x.part <> 0) SELECT 'type', t.oid, NULL::float8, n.nspname::text, t.typname::text, t.typtype::text, t.typcategory::text, t.typelem::text, t.typbasetype::text, COALESCE(r.rngsubtype, 0)::text, COALESCE(m.rngtypid, 0)::text FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace LEFT JOIN pg_range r ON r.rngtypid = t.oid LEFT JOIN pg_range m ON m.rngmultitypid = t.oid WHERE t.oid IN (SELECT oid FROM parts) UNION ALL SELECT 'label', e.enumtypid, e.enumsortorder::float8, e.enumlabel::text, NULL, NULL, NULL, NULL, NULL, NULL, NULL FROM pg_enum e WHERE e.enumtypid IN (SELECT oid FROM parts) UNION ALL SELECT 'field', t.oid, a.attnum::float8, a.attname::text, a.atttypid::text, NULL, NULL, NULL, NULL, NULL, NULL FROM pg_type t JOIN pg_attribute a ON a.attrelid = t.typrelid WHERE t.typtype = 'c' AND a.attnum > 0 AND NOT a.attisdropped AND t.oid IN (SELECT oid FROM parts) ORDER BY 1, 2, 3"

/// The tests of the fixed statements.
pub fn tests() -> TestSuite {
  describe("dream_postgres/internal/driver/fixed_statement", [
    it("writes each fixed statement as one Query message", fn() {
      // Arrange
      let statements = [
        built_in_types_load,
        type_lookup,
        health_check,
        rollback,
      ]

      // Act
      let messages = map(statements, format_query_message)

      // Assert
      messages
      |> should
      |> be_equal([
        <<"Q", 830:32, built_in_types_text:utf8, 0>>,
        <<"Q", 1379:32, type_lookup_text:utf8, 0>>,
        <<"Q", 13:32, "SELECT 1":utf8, 0>>,
        <<"Q", 13:32, "ROLLBACK":utf8, 0>>,
      ])
      |> or_fail_with("Expected one Query message for each statement")
    }),
    it(
      "writes each fixed statement with no parameter as Parse, Bind, Describe, Execute and Sync",
      fn() {
        // Arrange
        let statements = [built_in_types_load, health_check, rollback]

        // Act
        let messages = map(statements, get_prepare_and_run_messages(_, []))

        // Assert
        messages
        |> should
        |> be_equal([
          <<
            "P", 833:32, 0, built_in_types_text:utf8, 0, 0:16, "B", 12:32, 0, 0,
            0:16, 0:16, 0:16, "D", 6:32, "P", 0, "E", 9:32, 0, 0:32, "S", 4:32,
          >>,
          <<
            "P", 16:32, 0, "SELECT 1":utf8, 0, 0:16, "B", 12:32, 0, 0, 0:16,
            0:16, 0:16, "D", 6:32, "P", 0, "E", 9:32, 0, 0:32, "S", 4:32,
          >>,
          <<
            "P", 16:32, 0, "ROLLBACK":utf8, 0, 0:16, "B", 12:32, 0, 0, 0:16,
            0:16, 0:16, "D", 6:32, "P", 0, "E", 9:32, 0, 0:32, "S", 4:32,
          >>,
        ])
        |> or_fail_with("Expected the five messages for each statement")
      },
    ),
    it("sends the type OID of a type lookup as one text parameter", fn() {
      // Arrange
      let type_id = 287_145

      // Act
      let messages = get_prepare_and_run_messages(type_lookup, [type_id])

      // Assert
      messages
      |> should
      |> be_equal(<<
        "P", 1382:32, 0, type_lookup_text:utf8, 0, 0:16, "B", 22:32, 0, 0, 0:16,
        1:16, 6:32, "287145":utf8, 0:16, "D", 6:32, "P", 0, "E", 9:32, 0, 0:32,
        "S", 4:32,
      >>)
      |> or_fail_with("Expected the OID as the one text parameter of Bind")
    }),
  ])
}
