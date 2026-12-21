//// The sessions of the codec probes: one public connection to each driver
//// server, with the server's type catalog, and the version that a group of
//// tests probes. Start them with `start` and stop them with `stop` in the
//// lifecycle hooks of a suite, and pick the version of a group with
//// `choose_version` in its `before_all`.

import dream_postgres/codec.{type Codec, nullable, text}
import dream_postgres/config.{TimeoutAfter, set_pool_size, set_query_timeout}
import dream_postgres/pool.{type Connection, start_pool, stop_pool}
import dream_postgres/query.{one, parameter, query, run_sql}
import dream_postgres/raw.{
  type TypeDescription, type TypeKind, Array, Base, Composite, Domain, Enum,
  Multirange, Pseudo, Range, TypeDescription,
}
import dream_postgres/row.{column, row, single}
import driver/servers.{type Server, driver_servers}
import fixtures/server_pools
import gleam/dict.{type Dict, from_list}
import gleam/int.{parse, to_string}
import gleam/list.{each, find, try_map}
import gleam/option.{type Option}
import gleam/result.{all, map_error, replace, replace_error, try, values}
import gleam/string.{inspect, split, split_once}

/// One connection to one driver server, with the server's type catalog.
pub type ProbeSession {
  ProbeSession(
    version: Int,
    connection: Connection,
    types: Dict(Int, TypeDescription),
  )
}

/// The session of each driver server, and the version that the tests of a
/// group probe.
pub type ProbeSessions {
  ProbeSessions(sessions: List(ProbeSession), version: Int)
}

// The settings of each session, so the texts do not depend on the server's
// defaults, and the temporary types of the composite, enum and domain
// probes. The temporary types go away with the session.
const session_setup =
  "
SET TimeZone = 'UTC';
SET DateStyle = 'ISO, MDY';
SET IntervalStyle = 'postgres';
SET extra_float_digits = 1;
CREATE TYPE pg_temp.probe_mood AS ENUM ('sad', 'ok', 'happy');
CREATE TYPE pg_temp.probe_address AS (street text, number int4, note text);
CREATE DOMAIN pg_temp.probe_positive AS int4 CHECK (VALUE > 0);
CREATE DOMAIN pg_temp.probe_price AS numeric(10,2);
CREATE DOMAIN pg_temp.probe_span AS numrange;
CREATE DOMAIN pg_temp.probe_embedding AS vector(3);
CREATE DOMAIN pg_temp.probe_feeling AS pg_temp.probe_mood;
CREATE DOMAIN pg_temp.probe_home AS pg_temp.probe_address;
CREATE TYPE pg_temp.probe_line_item AS (amount numeric, quantity int4);
CREATE TYPE pg_temp.probe_order AS (item pg_temp.probe_line_item, note text);
CREATE TYPE pg_temp.probe_word_range AS RANGE (subtype = text, collation = \"C\");
CREATE TEMP TABLE probe_counts AS SELECT generate_series(1, 5) AS n;
ANALYZE probe_counts;
"

// Every type except the row types of tables, with the parts that a type
// description needs. The composite types are only the temporary ones.
const catalog_query =
  "
SELECT t.oid::text, n.nspname::text, t.typname::text, t.typtype::text, t.typcategory::text, t.typelem::text,
  t.typbasetype::text, coalesce(r.rngsubtype, 0)::text, coalesce(m.rngtypid, 0)::text,
  coalesce((SELECT string_agg(e.enumlabel, ',' ORDER BY e.enumsortorder)
    FROM pg_enum e WHERE e.enumtypid = t.oid), ''),
  coalesce((SELECT string_agg(a.attname || ':' || a.atttypid, ','
      ORDER BY a.attnum)
    FROM pg_attribute a
    WHERE a.attrelid = t.typrelid AND a.attnum > 0 AND NOT a.attisdropped),
    '')
FROM pg_type t
JOIN pg_namespace n ON n.oid = t.typnamespace
LEFT JOIN pg_range r ON r.rngtypid = t.oid
LEFT JOIN pg_range m ON m.rngmultitypid = t.oid
WHERE t.typtype <> 'c' OR n.nspname LIKE 'pg_temp%'
"

/// Starts one session on each driver server. When one cannot start, the
/// others stop again. No version is chosen yet.
///
/// ## Example
///
/// ```gleam
/// describe(
///   "codec probes",
///   context.setup(probe_sessions.start, teardown: probe_sessions.stop),
///   [],
/// )
/// ```
pub fn start() -> Result(ProbeSessions, String) {
  let started = list.map(driver_servers(), start_session)
  case all(started) {
    Ok(sessions) -> Ok(ProbeSessions(sessions:, version: 0))
    Error(reason) -> {
      started |> values |> stop_each
      Error(reason)
    }
  }
}

/// Stops the connection of each session.
///
/// ## Example
///
/// ```gleam
/// context.setup(probe_sessions.start, teardown: probe_sessions.stop)
/// ```
pub fn stop(sessions: ProbeSessions) -> Result(Nil, String) {
  stop_each(sessions.sessions)
  Ok(Nil)
}

/// A `before_all` hook that makes `version` the version of the tests of a
/// group. The hook fails when no session has that version.
///
/// ## Example
///
/// ```gleam
/// group("PostgreSQL 16", [before_all(probe_sessions.choose_version(16))])
/// ```
pub fn choose_version(
  version: Int,
) -> fn(ProbeSessions) -> Result(ProbeSessions, String) {
  fn(sessions: ProbeSessions) {
    let chosen_sessions = ProbeSessions(..sessions, version:)
    chosen(chosen_sessions) |> replace(chosen_sessions)
  }
}

/// The session of the chosen version.
///
/// ## Example
///
/// ```gleam
/// probe_sessions.chosen(sessions)
/// // -> Ok(ProbeSession(version: 16, ..))
/// ```
pub fn chosen(sessions: ProbeSessions) -> Result(ProbeSession, String) {
  find(sessions.sessions, fn(session) { session.version == sessions.version })
  |> replace_error(
    "no probe session for PostgreSQL " <> to_string(sessions.version),
  )
}

/// Send one typed parameter and read the server's text representation.
pub fn write_text(
  session: ProbeSession,
  codec: Codec(a),
  value: a,
  sql: String,
) -> Result(Option(String), String) {
  query(sql)
  |> parameter(codec, value)
  |> one(single(nullable(text)), session.connection)
  |> map_error(inspect)
}

fn stop_each(sessions: List(ProbeSession)) -> Nil {
  each(sessions, fn(session) { stop_pool(session.connection) })
}

fn start_session(server: Server) -> Result(ProbeSession, String) {
  let settings =
    server_pools.config(server.port)
    |> set_pool_size(1)
    |> set_query_timeout(TimeoutAfter(5000))
  use connection <- try(start_pool(settings) |> map_error(inspect))
  case prepare_session(connection) {
    Ok(types) -> Ok(ProbeSession(version: server.version, connection:, types:))
    Error(reason) -> {
      stop_pool(connection)
      Error(reason)
    }
  }
}

fn prepare_session(
  connection: Connection,
) -> Result(Dict(Int, TypeDescription), String) {
  use Nil <- try(run_sql(session_setup, connection) |> map_error(inspect))
  use rows <- try(
    query(catalog_query)
    |> query.all(read_catalog_row(), connection)
    |> map_error(inspect),
  )
  use descriptions <- try(all(rows))
  Ok(
    descriptions
    |> list.map(fn(description) { #(description.id, description) })
    |> from_list,
  )
}

fn read_catalog_row() {
  use id <- column(text)
  use schema <- column(text)
  use name <- column(text)
  use type_code <- column(text)
  use category <- column(text)
  use element <- column(text)
  use base <- column(text)
  use subtype <- column(text)
  use range_type <- column(text)
  use labels <- column(text)
  use fields <- column(text)
  row(parse_type(
    id,
    schema,
    name,
    type_code,
    category,
    [element, base, subtype, range_type],
    labels,
    fields,
  ))
}

fn parse_type(id, schema, name, type_code, category, parts, labels, fields) {
  use id <- try(catalog_int(id))
  use kind <- try(type_kind(type_code, category, parts, labels, fields))
  Ok(TypeDescription(id:, schema:, name:, kind:))
}

fn type_kind(
  type_code: String,
  category: String,
  type_ids: List(String),
  labels: String,
  fields: String,
) -> Result(TypeKind, String) {
  use parsed <- try(try_map(type_ids, catalog_int))
  create_type_kind(type_code, category, parsed, labels, fields)
}

fn composite_field(text: String) -> Result(#(String, Int), String) {
  use #(name, type_id) <- try(
    split_once(text, ":")
    |> replace_error("a composite field has no type: " <> text),
  )
  catalog_int(type_id) |> result.map(fn(id) { #(name, id) })
}

fn catalog_int(text: String) -> Result(Int, String) {
  parse(text) |> replace_error("not an integer: " <> text)
}

fn create_type_kind(
  type_code: String,
  category: String,
  parsed: List(Int),
  labels: String,
  fields: String,
) {
  case type_code, category, parsed {
    "b", "A", [element, _, _, _] -> Ok(Array(element))
    "b", _, _ -> Ok(Base)
    "e", _, _ -> Ok(Enum(split(labels, ",")))
    "c", _, _ ->
      split(fields, ",")
      |> try_map(composite_field)
      |> result.map(Composite)
    "d", _, [_, base, _, _] -> Ok(Domain(base))
    "r", _, [_, _, subtype, _] -> Ok(Range(subtype))
    "m", _, [_, _, _, range_type] -> Ok(Multirange(range_type))
    _, _, _ -> Ok(Pseudo)
  }
}
