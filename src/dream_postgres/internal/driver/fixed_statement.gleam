//// The fixed statements: SQL whose text is written in the driver, which the
//// driver sends on its own, from its own processes: the type catalog's
//// load of the built-in types and its lookup of one type, a pool member's
//// health check, and a pool member's ROLLBACK. The set is closed: its only
//// values are the constants of this module, and no function makes one
//// from a `String`.
////
//// So their encoding cannot fail. Each value is a fixed text with no zero
//// byte, far below the 2 GiB limit of a message length. A parameter of a
//// fixed statement is an `Int`, sent as its decimal text, which cannot fail
//// either. `query_message` and `prepare_and_run_messages` give the bytes
//// with no `Result`. The two tests of
//// `test/driver/fixed_statement_test.gleam` check the exact bytes of each
//// value in both protocols. A new value of this module must join the
//// lists of both tests.
////
//// A listener's LISTEN and UNLISTEN are not in the set: each holds the
//// caller's channel, so its encoding stays checked.
////
//// This module is internal to Dream Postgres.

import gleam/bit_array.{byte_size, concat}
import gleam/int.{sum, to_string}
import gleam/list.{length, map}

/// A fixed statement: SQL whose text is written in the driver.
pub opaque type FixedStatement {
  FixedStatement(text: String)
}

/// The load of the built-in types: every type with an OID below 16384,
/// which `initdb` makes and which is the same in every session of a server.
/// No user can make such a type, also in a transaction: PostgreSQL gives
/// every object made after `initdb` an OID of 16384 or more, and skips 0 to
/// 16383 when the OID counter wraps (`FirstNormalObjectId` in PostgreSQL's
/// `access/transam.h`). So its rows can be shared by every connection.
///
/// It is one statement, so its rows come from one snapshot. Each row has 11
/// text columns: the row kind (`type`, `label` or `field`), the type OID, a
/// position that orders the labels of an enum and the fields of a
/// composite, and the facts of the row kind. A range or multirange part
/// that a type does not have is 0. `driver/catalog_table` reads the rows.
pub const built_in_types_load =
  FixedStatement(
    "SELECT 'type', t.oid, NULL::float8, n.nspname::text, t.typname::text, t.typtype::text, t.typcategory::text, t.typelem::text, t.typbasetype::text, COALESCE(r.rngsubtype, 0)::text, COALESCE(m.rngtypid, 0)::text FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace LEFT JOIN pg_range r ON r.rngtypid = t.oid LEFT JOIN pg_range m ON m.rngmultitypid = t.oid WHERE t.oid < 16384 UNION ALL SELECT 'label', e.enumtypid, e.enumsortorder::float8, e.enumlabel::text, NULL, NULL, NULL, NULL, NULL, NULL, NULL FROM pg_enum e WHERE e.enumtypid < 16384 UNION ALL SELECT 'field', t.oid, a.attnum::float8, a.attname::text, a.atttypid::text, NULL, NULL, NULL, NULL, NULL, NULL FROM pg_type t JOIN pg_attribute a ON a.attrelid = t.typrelid WHERE t.typtype = 'c' AND a.attnum > 0 AND NOT a.attisdropped AND t.oid < 16384 ORDER BY 1, 2, 3",
  )

/// The lookup of one type, with every type that it is made of: the element
/// of an array, the base of a domain, the subtype of a range, the range of
/// a multirange and the type of each field of a composite, and their parts
/// in turn. Its one parameter, `$1`, is the type OID. It runs on the
/// caller's connection, in the caller's transaction when it has one, so it
/// finds a type that the transaction made before it commits. Its rows have
/// the columns of `built_in_types_load`.
pub const type_lookup =
  FixedStatement(
    "WITH RECURSIVE parts(oid) AS (SELECT $1::oid UNION SELECT x.part FROM parts p JOIN pg_type t ON t.oid = p.oid CROSS JOIN LATERAL (SELECT t.typelem UNION ALL SELECT t.typbasetype UNION ALL SELECT r.rngsubtype FROM pg_range r WHERE r.rngtypid = t.oid UNION ALL SELECT m.rngtypid FROM pg_range m WHERE m.rngmultitypid = t.oid UNION ALL SELECT a.atttypid FROM pg_attribute a WHERE a.attrelid = t.typrelid AND t.typtype = 'c' AND a.attnum > 0 AND NOT a.attisdropped) AS x(part) WHERE x.part <> 0) SELECT 'type', t.oid, NULL::float8, n.nspname::text, t.typname::text, t.typtype::text, t.typcategory::text, t.typelem::text, t.typbasetype::text, COALESCE(r.rngsubtype, 0)::text, COALESCE(m.rngtypid, 0)::text FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace LEFT JOIN pg_range r ON r.rngtypid = t.oid LEFT JOIN pg_range m ON m.rngmultitypid = t.oid WHERE t.oid IN (SELECT oid FROM parts) UNION ALL SELECT 'label', e.enumtypid, e.enumsortorder::float8, e.enumlabel::text, NULL, NULL, NULL, NULL, NULL, NULL, NULL FROM pg_enum e WHERE e.enumtypid IN (SELECT oid FROM parts) UNION ALL SELECT 'field', t.oid, a.attnum::float8, a.attname::text, a.atttypid::text, NULL, NULL, NULL, NULL, NULL, NULL FROM pg_type t JOIN pg_attribute a ON a.attrelid = t.typrelid WHERE t.typtype = 'c' AND a.attnum > 0 AND NOT a.attisdropped AND t.oid IN (SELECT oid FROM parts) ORDER BY 1, 2, 3",
  )

/// The health check of an idle pool member.
pub const health_check = FixedStatement("SELECT 1")

/// The ROLLBACK of a pool member whose connection comes back inside a
/// transaction.
pub const rollback = FixedStatement("ROLLBACK")

/// The Query message of the statement, for the simple query protocol.
///
/// ## Parameters
///
/// - `sql`: the statement
///
/// ## Returns
///
/// The bytes of one Query message.
pub fn format_query_message(sql: FixedStatement) -> BitArray {
  <<"Q", { byte_size(<<sql.text:utf8>>) + 5 }:32, sql.text:utf8, 0>>
}

/// The messages that prepare and run the statement in one round trip with
/// the extended protocol: Parse of the unnamed statement with no parameter
/// type, Bind of the unnamed portal with each parameter as text and text
/// results, Describe of the portal, Execute with no row limit, and Sync.
///
/// ## Parameters
///
/// - `sql`: the statement
/// - `parameters`: the value of each `$n` of the statement, in order
///
/// ## Returns
///
/// The bytes of the five messages.
pub fn get_prepare_and_run_messages(
  sql: FixedStatement,
  parameters: List(Int),
) -> BitArray {
  let values = map(parameters, get_parameter_value)
  let values_size = values |> map(byte_size) |> sum
  <<
    "P",
    { byte_size(<<sql.text:utf8>>) + 8 }:32,
    0,
    sql.text:utf8,
    0,
    0:16,
    "B",
    { 12 + values_size }:32,
    0,
    0,
    0:16,
    { length(parameters) }:16,
    concat(values):bits,
    0:16,
    "D",
    6:32,
    "P",
    0,
    "E",
    9:32,
    0,
    0:32,
    "S",
    4:32,
  >>
}

/// The length and the decimal text of one parameter, as Bind sends it.
fn get_parameter_value(parameter: Int) -> BitArray {
  let text = <<to_string(parameter):utf8>>
  <<byte_size(text):32, text:bits>>
}
