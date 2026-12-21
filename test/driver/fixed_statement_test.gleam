//// Check each fixed statement at a loopback PostgreSQL endpoint. The pool
//// uses the simple protocol for health and rollback. The catalog uses the
//// extended protocol for its built-in types and one parameterized lookup.

import dream_postgres/config.{set_health_check_interval}
import dream_postgres/query.{run_sql}
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import driver/proxy.{CheckFrames, Simple}
import fixtures/catalog_peer.{rejected_lookup}
import fixtures/protocol_peer.{refusal}
import fixtures/query_peer.{run_configured, run_script}

/// The text of the load of the built-in types, as the protocol must carry
/// it.
const built_in_types_text =
  "SELECT 'type', t.oid, NULL::float8, n.nspname::text, t.typname::text, t.typtype::text, t.typcategory::text, t.typelem::text, t.typbasetype::text, COALESCE(r.rngsubtype, 0)::text, COALESCE(m.rngtypid, 0)::text FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace LEFT JOIN pg_range r ON r.rngtypid = t.oid LEFT JOIN pg_range m ON m.rngmultitypid = t.oid WHERE t.oid < 16384 UNION ALL SELECT 'label', e.enumtypid, e.enumsortorder::float8, e.enumlabel::text, NULL, NULL, NULL, NULL, NULL, NULL, NULL FROM pg_enum e WHERE e.enumtypid < 16384 UNION ALL SELECT 'field', t.oid, a.attnum::float8, a.attname::text, a.atttypid::text, NULL, NULL, NULL, NULL, NULL, NULL FROM pg_type t JOIN pg_attribute a ON a.attrelid = t.typrelid WHERE t.typtype = 'c' AND a.attnum > 0 AND NOT a.attisdropped AND t.oid < 16384 ORDER BY 1, 2, 3"

/// The text of the lookup of one type, as the protocol must carry it.
const type_lookup_text =
  "WITH RECURSIVE parts(oid) AS (SELECT $1::oid UNION SELECT x.part FROM parts p JOIN pg_type t ON t.oid = p.oid CROSS JOIN LATERAL (SELECT t.typelem UNION ALL SELECT t.typbasetype UNION ALL SELECT r.rngsubtype FROM pg_range r WHERE r.rngtypid = t.oid UNION ALL SELECT m.rngtypid FROM pg_range m WHERE m.rngmultitypid = t.oid UNION ALL SELECT a.atttypid FROM pg_attribute a WHERE a.attrelid = t.typrelid AND t.typtype = 'c' AND a.attnum > 0 AND NOT a.attisdropped) AS x(part) WHERE x.part <> 0) SELECT 'type', t.oid, NULL::float8, n.nspname::text, t.typname::text, t.typtype::text, t.typcategory::text, t.typelem::text, t.typbasetype::text, COALESCE(r.rngsubtype, 0)::text, COALESCE(m.rngtypid, 0)::text FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace LEFT JOIN pg_range r ON r.rngtypid = t.oid LEFT JOIN pg_range m ON m.rngmultitypid = t.oid WHERE t.oid IN (SELECT oid FROM parts) UNION ALL SELECT 'label', e.enumtypid, e.enumsortorder::float8, e.enumlabel::text, NULL, NULL, NULL, NULL, NULL, NULL, NULL FROM pg_enum e WHERE e.enumtypid IN (SELECT oid FROM parts) UNION ALL SELECT 'field', t.oid, a.attnum::float8, a.attname::text, a.atttypid::text, NULL, NULL, NULL, NULL, NULL, NULL FROM pg_type t JOIN pg_attribute a ON a.attrelid = t.typrelid WHERE t.typtype = 'c' AND a.attnum > 0 AND NOT a.attisdropped AND t.oid IN (SELECT oid FROM parts) ORDER BY 1, 2, 3"

/// Verify lengths, tags, terminators, SQL, parameters and result formats.
pub fn tests() -> TestSuite {
  describe("the fixed statements on a public pool", [
    it("uses one Query frame for the idle health check", fn() {
      // Arrange
      let expected = <<"Q", 13:32, "SELECT 1", 0>>
      let answer = <<"C", 13:32, "SELECT 1", 0, "Z", 5:32, "I">>
      // Act
      let observed =
        run_configured(
          set_health_check_interval(_, 250),
          [CheckFrames(expected, answer)],
          fn(_pool) { Nil },
        )
      // Assert
      observed
      |> should
      |> be_equal(Ok(Nil))
      |> or_fail_with("Expected SELECT 1 in a simple query")
    }),
    it("uses one Query frame to roll back an abandoned transaction", fn() {
      // Arrange
      let started = Simple(<<"C", 10:32, "BEGIN", 0, "Z", 5:32, "T">>)
      let expected = <<"Q", 13:32, "ROLLBACK", 0>>
      let answer = <<"C", 13:32, "ROLLBACK", 0, "Z", 5:32, "I">>
      // Act
      let observed =
        run_script([started, CheckFrames(expected, answer)], run_sql("BEGIN", _))
      // Assert
      observed
      |> should
      |> be_ok
      |> be_equal(Ok(Nil))
      |> or_fail_with("Expected ROLLBACK on return to the pool")
    }),
    it(
      "loads built-in types with Parse, Bind, Describe, Execute and Sync",
      fn() {
        // Arrange
        let expected = <<
          "P", 833:32, 0, built_in_types_text:utf8, 0, 0:16, "B", 12:32, 0, 0,
          0:16, 0:16, 0:16, "D", 6:32, "P", 0, "E", 9:32, 0, 0:32, "S", 4:32,
        >>
        // Act
        let observed = check_lookup(23, expected)
        // Assert
        observed
        |> should
        |> be_ok
        |> or_fail_with("Expected the exact unparameterized catalog request")
      },
    ),
    it("sends the type OID of a type lookup as one text parameter", fn() {
      // Arrange
      let expected = <<
        "P", 1382:32, 0, type_lookup_text:utf8, 0, 0:16, "B", 22:32, 0, 0, 0:16,
        1:16, 6:32, "287145":utf8, 0:16, "D", 6:32, "P", 0, "E", 9:32, 0, 0:32,
        "S", 4:32,
      >>
      // Act
      let observed = check_lookup(287_145, expected)
      // Assert
      observed
      |> should
      |> be_ok
      |> or_fail_with("Expected the OID as the one text parameter of Bind")
    }),
  ])
}

fn check_lookup(type_id, expected) {
  let response = <<{ refusal() }:bits, "Z", 5:32, "I">>
  rejected_lookup(type_id, CheckFrames(expected, response))
}
