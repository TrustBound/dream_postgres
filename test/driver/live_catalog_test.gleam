//// Each operation is an ordinary query on its own connection. A unique
//// schema lives inside a transaction which is always rolled back. Arrays
//// keep a domain's own type visible even when PostgreSQL flattens a
//// top-level domain in RowDescription.

import dream_postgres/codec.{int}
import dream_postgres/query.{one, query, run_sql}
import dream_postgres/raw.{
  type TypeDescription, Array, Base, Composite, Domain, Enum, Multirange, Pseudo,
  Range, TypeDescription,
}
import dream_postgres/row.{single}
import dream_test/matchers.{be_equal, be_ok, be_some, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import driver/servers.{type Server, driver_servers}
import fixtures/catalog_peer.{read_statement_types}
import fixtures/live_query.{run_session}
import gleam/int.{to_string}
import gleam/list.{find, map}
import gleam/result.{map_error, replace_error, try}
import gleam/string.{inspect, replace}
import matchers/be_equal_parts.{be_equal_parts}
import matchers/extract_catalog_type.{extract_catalog_type}

const chain =
  "CREATE DOMAIN {schema}.inner_range AS int4range; "
  <> "CREATE DOMAIN {schema}.outer_range AS {schema}.inner_range"

const range_type = TypeDescription(3904, "pg_catalog", "int4range", Range(23))

/// Check the exact description visible to a user interceptor.
pub fn tests() -> TestSuite {
  describe(
    "catalog types from live queries",
    map(driver_servers(), server_tests),
  )
}

fn server_tests(server: Server) {
  let port = server.port
  group("PostgreSQL " <> to_string(server.version), [
    check_builtin(
      port,
      "SELECT 1::int4",
      TypeDescription(23, "pg_catalog", "int4", Base),
    ),
    check_builtin(
      port,
      "SELECT ARRAY[1]",
      TypeDescription(1007, "pg_catalog", "_int4", Array(23)),
    ),
    check_builtin(port, "SELECT int4range(1, 2)", range_type),
    check_builtin(
      port,
      "SELECT int4multirange(int4range(1, 2))",
      TypeDescription(4451, "pg_catalog", "int4multirange", Multirange(3904)),
    ),
    check_builtin(
      port,
      "SELECT pg_sleep(0)",
      TypeDescription(2278, "pg_catalog", "void", Pseudo),
    ),
    check_extension(port, "hstore"),
    check_extension(port, "ltree"),
    check_extension(port, "vector"),
    check_type(
      port,
      "describes an enum outside the search path in label order",
      "CREATE TYPE {schema}.mood AS ENUM ('sad','happy'); ALTER TYPE {schema}.mood ADD VALUE 'calm' BEFORE 'happy'",
      "mood",
      Enum(["sad", "calm", "happy"]),
    ),
    check_type(
      port,
      "keeps live composite fields in order after a drop",
      "CREATE TYPE {schema}.trio AS (a int4, b text, c bool); ALTER TYPE {schema}.trio DROP ATTRIBUTE b",
      "trio",
      Composite([#("a", 23), #("c", 16)]),
    ),
    it("keeps the domain over the inner domain", fn() {
      // Act
      let result = in_schema(port, chain, read_chain)
      // Assert
      result
      |> should
      |> be_ok
      |> be_equal_parts
      |> or_fail_with("Expected outer_range to name the OID of inner_range")
    }),
    it("follows a domain over a domain to the underlying range", fn() {
      // Act
      let descriptions =
        in_schema(port, chain, fn(schema, connection) {
          read_array("outer_range", schema, connection)
        })
      // Assert
      descriptions
      |> should
      |> be_ok
      |> extract_catalog_type(type_id: 3904)
      |> be_some
      |> be_equal(range_type)
      |> or_fail_with("Expected int4range below both domains")
    }),
    it("follows a domain to a composite with both fields", fn() {
      // Arrange
      let setup =
        "CREATE TYPE {schema}.pair AS (left_side int4, right_side text); CREATE DOMAIN {schema}.checked_pair AS {schema}.pair"
      // Act
      let result = in_schema(port, setup, read_pair)
      // Assert
      result
      |> should
      |> be_ok
      |> be_equal_parts
      |> or_fail_with("Expected the complete pair beneath the domain")
    }),
  ])
}

fn check_builtin(port, sql, expected: TypeDescription) {
  it("describes " <> expected.name, fn() {
    // Act
    let descriptions = run_session(port, read_statement_types(sql, _))
    // Assert
    descriptions
    |> should
    |> be_ok
    |> extract_catalog_type(type_id: expected.id)
    |> be_some
    |> be_equal(expected)
    |> or_fail_with("Expected the original PostgreSQL type")
  })
}

fn check_extension(port, name) {
  it("describes the extension " <> name, fn() {
    // Act
    let result = run_session(port, read_type(name, Base, "public", _))
    // Assert
    result
    |> should
    |> be_ok
    |> be_equal_parts
    |> or_fail_with("Expected a base type of the public schema")
  })
}

fn check_type(port, name, setup, type_name, kind) {
  it(name, fn() {
    // Act
    let result =
      in_schema(port, setup, fn(schema, connection) {
        read_type(type_name, kind, schema, connection)
      })
    // Assert
    result
    |> should
    |> be_ok
    |> be_equal_parts
    |> or_fail_with("Expected the newly created type with all its parts")
  })
}

fn in_schema(port, setup, run) {
  let schema = "dream_types_" <> to_string(unique_number())
  let sql =
    "BEGIN; CREATE SCHEMA "
    <> schema
    <> "; "
    <> replace(setup, "{schema}", schema)
  run_session(port, run_in_schema(schema, sql, run, _))
}

fn run_in_schema(schema, sql, run, connection) {
  use Nil <- try(run_sql(sql, connection) |> map_error(inspect))
  let answer = run(schema, connection)
  use Nil <- try(run_sql("ROLLBACK", connection) |> map_error(inspect))
  answer
}

fn read_type(name, kind, schema, connection) {
  let sql = "SELECT NULL::" <> schema <> "." <> name
  use descriptions <- try(read_statement_types(sql, connection))
  compare_description(descriptions, schema, name, kind, connection)
}

fn compare_description(descriptions, schema, name, kind, connection) {
  use id <- try(type_id(schema, name, connection))
  use actual <- try(
    find(descriptions, fn(item: TypeDescription) { item.id == id })
    |> replace_error("No type description for " <> schema <> "." <> name),
  )
  Ok(#(actual, TypeDescription(id, schema, name, kind)))
}

fn type_id(schema, name, connection) {
  let sql = "SELECT '" <> schema <> "." <> name <> "'::regtype::oid::bigint"
  one(query(sql), single(int), connection) |> map_error(inspect)
}

fn read_array(name, schema, connection) {
  read_statement_types(
    "SELECT NULL::" <> schema <> "." <> name <> "[]",
    connection,
  )
}

fn read_chain(schema, connection) {
  use descriptions <- try(read_array("outer_range", schema, connection))
  use inner <- try(type_id(schema, "inner_range", connection))
  compare_description(
    descriptions,
    schema,
    "outer_range",
    Domain(inner),
    connection,
  )
}

fn read_pair(schema, connection) {
  use descriptions <- try(read_array("checked_pair", schema, connection))
  let kind = Composite([#("left_side", 23), #("right_side", 25)])
  compare_description(descriptions, schema, "pair", kind, connection)
}

@external(erlang, "driver_connection_test_ffi", "unique_lock_key")
fn unique_number() -> Int
