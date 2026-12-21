//// The sessions of the codec probes: one driver connection to each driver
//// server, with the server's type catalog, and the version that a group of
//// tests probes. Start them with `start` and stop them with `stop` in the
//// lifecycle hooks of a suite, and pick the version of a group with
//// `choose_version` in its `before_all`.

import dream_postgres/codec.{type Codec, codec_to_hidden}
import dream_postgres/internal/codec/codec_type.{accepts, encode}
import dream_postgres/internal/codec/value_reading.{type DecodeIssue}
import dream_postgres/internal/driver/connection
import dream_postgres/internal/driver/connection/backoff.{
  Backoff, get_jitter_delay,
}
import dream_postgres/internal/driver/connection/call.{type Connection}
import dream_postgres/internal/driver/connection/extended_query.{prepare, run}
import dream_postgres/internal/driver/connection/outcome.{type Outcome}
import dream_postgres/internal/driver/connection/settings.{
  CacheStatements, ConnectionConfig,
}
import dream_postgres/internal/driver/connection/simple_query.{run_simple_query}
import dream_postgres/internal/driver/connection/statement as connection_statement
import dream_postgres/internal/driver/deadline.{Within}
import dream_postgres/internal/driver/login/login_config.{PreferChannelBinding}
import dream_postgres/internal/driver/message.{Protocol30, TextFormat}
import dream_postgres/internal/driver/session_text.{utf8_text}
import dream_postgres/internal/driver/transport.{NoTls, TransportConfig}
import dream_postgres/raw.{
  type Cell, type TypeDescription, type TypeKind, Array, Base, Binary, Composite,
  Domain, Enum, Multirange, Null, Pseudo, Range, Text, TypeDescription,
}
import driver/servers.{type Server, database, driver_servers, password}
import gleam/bit_array
import gleam/dict.{type Dict, from_list, get}
import gleam/int.{parse}
import gleam/list.{each, find, length, try_map}
import gleam/option.{type Option, None, Some}
import gleam/result.{all, map_error, replace, replace_error, try, values}
import gleam/string.{inspect, split, split_once}

/// One connection to one driver server, with the server's type catalog.
pub type ProbeSession {
  ProbeSession(
    version: Int,
    connection: Connection(String),
    types: Dict(Int, TypeDescription),
  )
}

/// The session of each driver server, and the version that the tests of a
/// group probe.
pub type ProbeSessions {
  ProbeSessions(sessions: List(ProbeSession), version: Int)
}

/// Why a read on the server gave no value.
pub type ReadFailure {
  /// The server refused the query, or the reply had no cell.
  ReadRefused(reason: String)
  /// The codec does not take the column's type.
  ReadNotAccepted(codec_name: String, type_name: String)
  /// The codec could not read the cell.
  ReadDecodeFailed(issue: DecodeIssue)
}

/// The deadline of each call on a probe connection.
pub const deadline_milliseconds = 5000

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
SELECT t.oid, n.nspname, t.typname, t.typtype, t.typcategory, t.typelem,
  t.typbasetype, coalesce(r.rngsubtype, 0), coalesce(m.rngtypid, 0),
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
    "no probe session for PostgreSQL " <> int.to_string(sessions.version),
  )
}

/// The lookup of the types of the session's catalog, as a codec needs it.
///
/// ## Example
///
/// ```gleam
/// codec_type.accepts(codec, description, probe_sessions.lookup(session))
/// ```
pub fn lookup(
  session: ProbeSession,
) -> fn(Int) -> Result(TypeDescription, Nil) {
  fn(type_id) { get(session.types, type_id) }
}

/// The description of a type of the session's catalog.
///
/// ## Example
///
/// ```gleam
/// probe_sessions.type_of(session, 23)
/// // -> Ok(TypeDescription(id: 23, schema: "pg_catalog", name: "int4", ..))
/// ```
pub fn type_of(
  session: ProbeSession,
  type_id: Int,
) -> Result(TypeDescription, String) {
  get(session.types, type_id)
  |> replace_error("the type " <> int.to_string(type_id) <> " is unknown")
}

/// The first cell of the first row of an outcome.
///
/// ## Example
///
/// ```gleam
/// probe_sessions.first_cell(outcome)
/// // -> Ok(Text(<<"7">>))
/// ```
pub fn first_cell(outcome: Outcome(String)) -> Result(Cell, String) {
  outcome.result.rows
  |> list.first
  |> try(list.first)
  |> replace_error("the result has no cell")
}

/// Runs `sql` on the session with the value, written with `codec`, as
/// its parameter `$1`, and gives the text of the first cell: `None` for
/// NULL, or the reason that the run failed.
///
/// ## Example
///
/// ```gleam
/// probe_sessions.write_text(session, codec.int, 7, "SELECT $1::int4::text")
/// // -> Ok(Some("7"))
/// ```
pub fn write_text(
  session: ProbeSession,
  codec: Codec(a),
  value: a,
  sql: String,
) -> Result(Option(String), String) {
  use statement <- try(
    prepare(
      connection_statement.statement(sql),
      Within(deadline_milliseconds),
      session.connection,
    )
    |> map_error(inspect),
  )
  use parameter <- try(
    list.first(statement.parameters)
    |> replace_error("the statement has no parameter"),
  )
  use parameter_type <- try(type_of(session, parameter.type_id))
  use _ <- try(check_accepts(session, codec, parameter_type))
  use parameter_cell <- try(encode(
    codec_to_hidden(codec),
    value,
    parameter_type,
    lookup(session),
  ))
  use outcome <- try(
    run(
      connection_statement.statement(sql),
      [parameter_cell],
      [TextFormat],
      Within(deadline_milliseconds),
      session.connection,
    )
    |> map_error(inspect),
  )
  use first <- try(first_cell(outcome))
  get_first_text(first)
}

fn check_accepts(
  session: ProbeSession,
  codec: Codec(a),
  description: TypeDescription,
) -> Result(Nil, String) {
  case accepts(codec_to_hidden(codec), description, lookup(session)) {
    True -> Ok(Nil)
    False ->
      Error(
        codec_type.name(codec_to_hidden(codec))
        <> " does not take "
        <> description.name,
      )
  }
}

fn stop_each(sessions: List(ProbeSession)) -> Nil {
  each(sessions, fn(session) { connection.stop(session.connection) })
}

fn start_session(server: Server) -> Result(ProbeSession, String) {
  use address <- try(
    transport.address("localhost", server.port)
    |> map_error(inspect),
  )
  use login_config <- try(
    login_config.new(
      user: "dream",
      database: database,
      password: login_config.password(password),
      parameters: [],
      channel_binding: PreferChannelBinding,
      protocol_version: Protocol30,
      text: utf8_text(),
    )
    |> map_error(inspect),
  )
  use started <- try(
    connection.start(ConnectionConfig(
      transport: TransportConfig(address, NoTls, 5000, 500),
      login: login_config,
      setup_timeout_milliseconds: 5000,
      cancel_timeout_milliseconds: 2000,
      reconnect: Backoff(10, 60_000, get_jitter_delay),
      events: None,
      notifications: None,
      notices: None,
      statements: CacheStatements(limit: 512),
    ))
    |> map_error(inspect),
  )
  case prepare_session(started) {
    Ok(types) ->
      Ok(ProbeSession(version: server.version, connection: started, types:))
    Error(reason) -> {
      connection.stop(started)
      Error(reason)
    }
  }
}

fn prepare_session(
  started: Connection(String),
) -> Result(Dict(Int, TypeDescription), String) {
  use _ <- try(
    run_simple_query(
      connection_statement.statement(session_setup),
      Within(deadline_milliseconds),
      started,
    )
    |> map_error(inspect),
  )
  use outcome <- try(
    run(
      connection_statement.statement(catalog_query),
      [],
      [],
      Within(deadline_milliseconds),
      started,
    )
    |> map_error(inspect),
  )
  use descriptions <- try(try_map(outcome.result.rows, catalog_row))
  Ok(
    descriptions
    |> list.map(fn(description) { #(description.id, description) })
    |> from_list,
  )
}

fn catalog_row(cells: List(Cell)) -> Result(TypeDescription, String) {
  use texts <- try(try_map(cells, catalog_text))
  case texts {
    [
      id,
      schema,
      name,
      type_code,
      category,
      element,
      base,
      subtype,
      range_type,
      labels,
      fields,
    ] -> {
      use id <- try(catalog_int(id))
      use kind <- try(type_kind(
        type_code,
        category,
        [element, base, subtype, range_type],
        labels,
        fields,
      ))
      Ok(TypeDescription(id:, schema:, name:, kind:))
    }
    _ -> Error("a catalog row has " <> int.to_string(length(texts)))
  }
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

fn catalog_text(value: Cell) -> Result(String, String) {
  case value {
    Text(bytes:) ->
      bit_array.to_string(bytes)
      |> replace_error("a catalog cell is not UTF-8")
    Binary(..) | Null -> Error("a catalog cell is not text")
  }
}

fn catalog_int(text: String) -> Result(Int, String) {
  parse(text) |> replace_error("not an integer: " <> text)
}

fn get_first_text(first: Cell) {
  case first {
    Text(bytes:) ->
      bit_array.to_string(bytes)
      |> result.map(Some)
      |> replace_error("the server text is not UTF-8")
    Null -> Ok(None)
    Binary(..) -> Error("the server sent binary for a text column")
  }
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
