//// Observe warnings at login, between requests, during commands and
//// while the pool restores its only connection. The next successful
//// SELECT must have no warning of an earlier request on its spans.

import dream_postgres/boot_check.{command_check, validate_queries}
import dream_postgres/codec.{int}
import dream_postgres/copy.{run_copy_to}
import dream_postgres/query.{affected, query, run_sql}
import dream_postgres/row.{single}
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import driver/proxy.{Simple}
import driver/server_notices.{
  read_after_return, read_initial_notice, read_next_status,
  read_statement_notice,
}
import fixtures/expected_failure.{expect_failure}
import fixtures/notice_bytes.{warning_notice_bytes}
import fixtures/query_peer.{run_script}
import gleam/bit_array.{concat}
import gleam/result.{map_error, replace, try}
import gleam/string.{inspect}

/// The tests of the notices.
pub fn tests() -> TestSuite {
  describe("the notices of a connection", [
    subscriber_tests(),
    carry_over_tests(),
  ])
}

/// A statement that warns, then fails.
const warns_then_fails_sql =
  "DO $$BEGIN RAISE WARNING 'disk almost full'; RAISE EXCEPTION 'boom'; END$$"

/// A statement whose parse warns with 22P06 when standard_conforming_strings
/// is off.
const backslash_sql = "SELECT 'a\\\\b'"

/// Makes the parse of `backslash_sql` warn.
const nonstandard_strings_sql =
  "SET standard_conforming_strings = off; SET escape_string_warning = on"

/// Makes a function that warns, for a COPY of its result.
const warning_function_sql =
  "CREATE OR REPLACE FUNCTION pg_temp.warn() RETURNS int LANGUAGE plpgsql AS $$BEGIN RAISE WARNING 'copied'; RETURN 1; END$$"

fn subscriber_tests() {
  group("the notices subscriber gets", [
    it("a notice of the login", fn() {
      // Act
      let notice = {
        let login_answer =
          concat([
            <<"R":utf8, 8:32, 0:32>>,
            warning_notice_bytes("01000", "at login"),
            <<"Z":utf8, 5:32, "I":utf8>>,
          ])
        read_initial_notice(login_answer)
      }

      // Assert
      notice
      |> should
      |> be_ok
      |> be_equal("01000")
      |> or_fail_with("Expected the notice of the login")
    }),
    it("a notice that arrives while the connection is idle", fn() {
      // Act
      let notice = {
        let login_answer =
          concat([
            <<"R":utf8, 8:32, 0:32, "Z":utf8, 5:32, "I":utf8>>,
            warning_notice_bytes("01004", "while idle"),
          ])
        read_initial_notice(login_answer)
      }

      // Assert
      notice
      |> should
      |> be_ok
      |> be_equal("01004")
      |> or_fail_with("Expected the notice of the idle time")
    }),
    it("the warning of a failed statement", fn() {
      // Act
      let notice = read_statement_notice(warn_then_fail)

      // Assert
      notice
      |> should
      |> be_ok
      |> be_equal("01000")
      |> or_fail_with("Expected the warning of the failed statement")
    }),
    it("the notice of a prepare", fn() {
      // Act
      let notice = read_statement_notice(warn_on_prepare)

      // Assert
      notice
      |> should
      |> be_ok
      |> be_equal("22P06")
      |> or_fail_with("Expected the notice of the prepare")
    }),
    it("the warning of a COPY", fn() {
      // Act
      let notice = read_statement_notice(warn_on_copy)

      // Assert
      notice
      |> should
      |> be_ok
      |> be_equal("01000")
      |> or_fail_with("Expected the warning of the COPY")
    }),
  ])
}

fn carry_over_tests() {
  group("with no subscriber, the next outcome gets no notice", [
    it("of a prepare", fn() {
      // Act
      let outcome = read_next_status(warn_on_prepare)

      // Assert
      outcome
      |> should
      |> be_ok
      |> be_equal(#(1, []))
      |> or_fail_with("Expected no notice of the prepare")
    }),
    it("of a failed statement", fn() {
      // Act
      let outcome = read_next_status(warn_then_fail)

      // Assert
      outcome
      |> should
      |> be_ok
      |> be_equal(#(1, []))
      |> or_fail_with("Expected no warning of the failed statement")
    }),
    it("of the driver's own ROLLBACK", fn() {
      // Act
      let outcome = read_after_rollback()

      // Assert
      outcome
      |> should
      |> be_ok
      |> be_equal(#(1, []))
      |> or_fail_with("Expected no warning of the ROLLBACK")
    }),
  ])
}

fn warn_then_fail(pool) {
  affected(query(warns_then_fails_sql), pool) |> expect_failure
}

fn warn_on_prepare(pool) {
  use Nil <- try(run_sql(nonstandard_strings_sql, pool) |> map_error(inspect))
  validate_queries([[command_check(query(backslash_sql))]], pool)
  |> map_error(inspect)
}

fn warn_on_copy(pool) {
  use Nil <- try(run_sql(warning_function_sql, pool) |> map_error(inspect))
  run_copy_to(
    query("SELECT pg_temp.warn()"),
    pool,
    read: single(int),
    from: [],
    with: add_value,
  )
  |> replace(Nil)
  |> map_error(inspect)
}

fn add_value(rows, value) {
  [value, ..rows]
}

fn read_after_rollback() {
  let started = Simple(<<"C", 10:32, "BEGIN", 0, "Z", 5:32, "T">>)
  let warning = warning_notice_bytes("01000", "during automatic rollback")
  let restored =
    Simple(<<warning:bits, "C", 13:32, "ROLLBACK", 0, "Z", 5:32, "I">>)
  use result <- try(run_script([started, restored], start_transaction))
  result
}

fn start_transaction(pool) {
  use Nil <- try(run_sql("BEGIN", pool) |> map_error(inspect))
  read_after_return(pool)
}
