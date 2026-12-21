//// The check of the queries of an app against the live database, at boot.

import dream_errors.{type Error}
import dream_postgres/codec.{array, text}
import dream_postgres/error.{
  type PostgresError, NoDatabaseToVerify, SchemaChanged,
}
import dream_postgres/internal/driver/crypto.{Sha256}
import dream_postgres/internal/error/failure.{failure}
import dream_postgres/internal/pool/connection_state.{
  type HeldConnection, hold, lowest_layer,
}
import dream_postgres/internal/query/runner.{
  type Executor, AnsweringLayer, DatabaseLayer, validate_command, validate_rows,
}
import dream_postgres/pool.{type Connection, connection_to_hidden}
import dream_postgres/query.{
  type Query, named, one, parameter, query, query_to_hidden,
}
import dream_postgres/row.{type Row, row_to_hidden, single}
import gleam/bit_array.{base16_encode, from_string}
import gleam/list.{filter_map, flatten, reverse}
import gleam/option.{None}
import gleam/result.{partition}
import gleam/string.{lowercase}

/// A query and how its rows are read, for `validate_queries`. Make one with
/// `query_check` for a query whose rows are read, or `command_check` for a
/// command whose rows are not read.
pub opaque type QueryCheck {
  QueryCheck(check: fn(Executor) -> Result(Nil, Error(PostgresError)))
}

// --- The schema hash --------------------------------------------------------

/// The schema of a generated module when it was generated: the tables
/// that its queries read or write and the types that they name, each as
/// `quote_ident(schema).quote_ident(name)`, and the `load_schema_fingerprint`
/// of them then.
pub type SchemaFingerprint {
  /// Identifies a generated module and the database objects it expects at startup.
  SchemaFingerprint(
    /// The generated module, for example `app/models/user`.
    module: String,
    /// The tables, for example `public.users`.
    tables: List(String),
    /// The enums, composite types, ranges and multiranges, for example
    /// `public.mood`.
    types: List(String),
    /// The hash, 64 lower case hex digits.
    hash: String,
  )
}

/// The canonical text of the catalog facts of the tables of `$1` and the
/// types of `$2`, with the session settings that change the text pinned
/// for the query.
const schema_fingerprint_sql =
  "WITH RECURSIVE saved AS MATERIALIZED (
  SELECT
    current_setting('search_path') AS search_path,
    current_setting('TimeZone') AS time_zone,
    current_setting('DateStyle') AS date_style,
    current_setting('IntervalStyle') AS interval_style,
    current_setting('extra_float_digits') AS extra_float_digits,
    current_setting('quote_all_identifiers') AS quote_all_identifiers,
    current_setting('bytea_output') AS bytea_output,
    current_setting('standard_conforming_strings') AS standard_conforming_strings,
    current_setting('lc_monetary') AS lc_monetary
),
pinned AS MATERIALIZED (
  SELECT concat(
    set_config('search_path', 'pg_catalog', true),
    set_config('TimeZone', 'UTC', true),
    set_config('DateStyle', 'ISO, YMD', true),
    set_config('IntervalStyle', 'postgres', true),
    set_config('extra_float_digits', '1', true),
    set_config('quote_all_identifiers', 'off', true),
    set_config('bytea_output', 'hex', true),
    set_config('standard_conforming_strings', 'on', true),
    set_config('lc_monetary', 'C', true)
  ) AS settings
  FROM saved
),
requested AS (
  SELECT DISTINCT name FROM unnest($1::text[]) AS name
),
roots AS (
  SELECT requested.name, class.oid
  FROM requested
  LEFT JOIN (
    pg_class AS class
    JOIN pg_namespace AS namespace ON namespace.oid = class.relnamespace
  ) ON quote_ident(namespace.nspname) || '.' || quote_ident(class.relname)
    = requested.name
),
requested_types AS (
  SELECT DISTINCT name FROM unnest($2::text[]) AS name
),
type_roots AS (
  SELECT requested_types.name, type.oid, type.typtype
  FROM requested_types
  LEFT JOIN (
    pg_type AS type
    JOIN pg_namespace AS namespace ON namespace.oid = type.typnamespace
  ) ON quote_ident(namespace.nspname) || '.' || quote_ident(type.typname)
    = requested_types.name
),
relations AS (
  SELECT oid FROM roots WHERE oid IS NOT NULL
  UNION
  SELECT inherits.inhrelid
  FROM pg_inherits AS inherits
  JOIN relations ON inherits.inhparent = relations.oid
),
relation_set AS (
  SELECT DISTINCT oid FROM relations
),
named AS (
  SELECT class.*,
    quote_ident(namespace.nspname) || '.' || quote_ident(class.relname)
      AS qualified
  FROM relation_set
  JOIN pg_class AS class ON class.oid = relation_set.oid
  JOIN pg_namespace AS namespace ON namespace.oid = class.relnamespace
),
columns AS (
  SELECT named.qualified, attribute.*,
    row_number() OVER (
      PARTITION BY attribute.attrelid ORDER BY attribute.attnum
    ) AS position
  FROM named
  JOIN pg_attribute AS attribute ON attribute.attrelid = named.oid
  WHERE attribute.attnum > 0 AND NOT attribute.attisdropped
),
types AS (
  SELECT atttypid AS oid FROM columns
  UNION
  SELECT oid FROM type_roots WHERE oid IS NOT NULL
  UNION
  SELECT inner_type.oid
  FROM types
  JOIN pg_type AS type ON type.oid = types.oid
  LEFT JOIN pg_attribute AS field
    ON type.typtype = 'c' AND field.attrelid = type.typrelid
    AND field.attnum > 0 AND NOT field.attisdropped
  LEFT JOIN pg_range AS range ON range.rngtypid = type.oid
  LEFT JOIN pg_range AS multirange ON multirange.rngmultitypid = type.oid
  CROSS JOIN LATERAL unnest(ARRAY[
    CASE WHEN type.typtype = 'd' THEN type.typbasetype END,
    CASE WHEN type.typcategory = 'A' THEN type.typelem END,
    field.atttypid,
    range.rngsubtype,
    multirange.rngtypid
  ]) AS inner_type (oid)
  WHERE inner_type.oid IS NOT NULL AND inner_type.oid <> 0
),
type_set AS (
  SELECT DISTINCT oid FROM types
),
user_types AS (
  SELECT type.*, format_type(type.oid, NULL) AS qualified
  FROM type_set
  JOIN pg_type AS type ON type.oid = type_set.oid
),
lines AS (
  SELECT roots.name || ' missing' AS line
  FROM roots WHERE roots.oid IS NULL
  UNION ALL
  SELECT type_roots.name || ' type missing'
  FROM type_roots WHERE type_roots.oid IS NULL
  UNION ALL
  SELECT format_type(type_roots.oid, NULL) || ' type kind='
    || type_roots.typtype::text
  FROM type_roots WHERE type_roots.oid IS NOT NULL
  UNION ALL
  SELECT named.qualified || ' relation kind=' || named.relkind::text
    || ' row_security=' || named.relrowsecurity
    || ' force_row_security=' || named.relforcerowsecurity
    || ' before_row_triggers=' || EXISTS (
      SELECT FROM pg_trigger AS trigger
      WHERE trigger.tgrelid = named.oid AND NOT trigger.tgisinternal
        AND trigger.tgtype & 3 = 3
    )
    || ' instead_row_triggers=' || EXISTS (
      SELECT FROM pg_trigger AS trigger
      WHERE trigger.tgrelid = named.oid AND NOT trigger.tgisinternal
        AND trigger.tgtype & 65 = 65
    )
    || ' check_option=' || coalesce((
      SELECT option.option_value
      FROM pg_options_to_table(named.reloptions) AS option
      WHERE option.option_name = 'check_option'
    ), '')
    || ' partition_key=' || coalesce(pg_get_partkeydef(named.oid), '')
    || ' partition_bound='
    || coalesce(pg_get_expr(named.relpartbound, named.oid), '')
  FROM named
  UNION ALL
  SELECT named.qualified || ' view definition=' || pg_get_viewdef(named.oid)
  FROM named
  WHERE named.relkind IN ('v', 'm')
  UNION ALL
  SELECT named.qualified || ' inherits '
    || quote_ident(namespace.nspname) || '.' || quote_ident(parent.relname)
  FROM named
  JOIN pg_inherits AS inherits ON inherits.inhrelid = named.oid
  JOIN pg_class AS parent ON parent.oid = inherits.inhparent
  JOIN pg_namespace AS namespace ON namespace.oid = parent.relnamespace
  UNION ALL
  SELECT columns.qualified || ' column ' || quote_ident(columns.attname)
    || ' position=' || columns.position
    || ' type=' || format_type(columns.atttypid, columns.atttypmod)
    || ' not_null=' || columns.attnotnull
    || ' has_default=' || columns.atthasdef
    || ' identity=' || columns.attidentity::text
    || ' generated=' || columns.attgenerated::text
    || ' generation=' || coalesce((
      SELECT pg_get_expr(generation.adbin, generation.adrelid)
      FROM pg_attrdef AS generation
      WHERE generation.adrelid = columns.attrelid
        AND generation.adnum = columns.attnum
        AND columns.attgenerated <> ''
    ), '')
  FROM columns
  UNION ALL
  SELECT named.qualified || ' constraint '
    || quote_ident(constraint_row.conname)
    || ' type=' || constraint_row.contype::text
    || ' validated=' || constraint_row.convalidated
    || ' definition=' || pg_get_constraintdef(constraint_row.oid)
  FROM named
  JOIN pg_constraint AS constraint_row ON constraint_row.conrelid = named.oid
  UNION ALL
  SELECT named.qualified || ' index ' || quote_ident(index_class.relname)
    || ' unique=' || index_row.indisunique
    || ' valid=' || index_row.indisvalid
    || ' definition=' || pg_get_indexdef(index_row.indexrelid)
  FROM named
  JOIN pg_index AS index_row ON index_row.indrelid = named.oid
  JOIN pg_class AS index_class ON index_class.oid = index_row.indexrelid
  UNION ALL
  SELECT named.qualified || ' rule ' || quote_ident(rule.rulename)
    || ' enabled=' || rule.ev_enabled::text
    || ' definition=' || pg_get_ruledef(rule.oid)
  FROM named
  JOIN pg_rewrite AS rule ON rule.ev_class = named.oid
  WHERE rule.rulename <> '_RETURN'
  UNION ALL
  SELECT named.qualified || ' policy ' || quote_ident(policy.polname)
    || ' command=' || policy.polcmd::text
    || ' permissive=' || policy.polpermissive
    || ' roles=' || (
      SELECT string_agg(roles.name, ',' ORDER BY roles.name COLLATE \"C\")
      FROM (
        SELECT CASE WHEN role_oid = 0 THEN 'public'
          ELSE quote_ident(pg_get_userbyid(role_oid)) END AS name
        FROM unnest(policy.polroles) AS role_oid
      ) AS roles
    )
    || ' using=' || coalesce(pg_get_expr(policy.polqual, policy.polrelid), '')
    || ' with_check='
    || coalesce(pg_get_expr(policy.polwithcheck, policy.polrelid), '')
  FROM named
  JOIN pg_policy AS policy ON policy.polrelid = named.oid
  UNION ALL
  SELECT user_types.qualified || ' domain base='
    || format_type(user_types.typbasetype, user_types.typtypmod)
    || ' not_null=' || user_types.typnotnull
  FROM user_types
  WHERE user_types.typtype = 'd'
  UNION ALL
  SELECT user_types.qualified || ' domain_constraint '
    || quote_ident(constraint_row.conname)
    || ' type=' || constraint_row.contype::text
    || ' validated=' || constraint_row.convalidated
    || ' definition=' || pg_get_constraintdef(constraint_row.oid)
  FROM user_types
  JOIN pg_constraint AS constraint_row
    ON constraint_row.contypid = user_types.oid
  UNION ALL
  SELECT user_types.qualified || ' enum labels=' || (
      SELECT string_agg(
        quote_literal(enum.enumlabel), ',' ORDER BY enum.enumsortorder
      )
      FROM pg_enum AS enum WHERE enum.enumtypid = user_types.oid
    )
  FROM user_types
  WHERE user_types.typtype = 'e'
  UNION ALL
  SELECT user_types.qualified || ' field ' || quote_ident(field.attname)
    || ' position=' || row_number() OVER (
      PARTITION BY field.attrelid ORDER BY field.attnum
    )
    || ' type=' || format_type(field.atttypid, field.atttypmod)
  FROM user_types
  JOIN pg_attribute AS field ON field.attrelid = user_types.typrelid
  WHERE user_types.typtype = 'c' AND field.attnum > 0
    AND NOT field.attisdropped
  UNION ALL
  SELECT user_types.qualified || ' range subtype='
    || format_type(range.rngsubtype, NULL)
  FROM user_types
  JOIN pg_range AS range ON range.rngtypid = user_types.oid
)
SELECT CASE
  WHEN concat(
    set_config('search_path', saved.search_path, true),
    set_config('TimeZone', saved.time_zone, true),
    set_config('DateStyle', saved.date_style, true),
    set_config('IntervalStyle', saved.interval_style, true),
    set_config('extra_float_digits', saved.extra_float_digits, true),
    set_config('quote_all_identifiers', saved.quote_all_identifiers, true),
    set_config('bytea_output', saved.bytea_output, true),
    set_config(
      'standard_conforming_strings', saved.standard_conforming_strings, true
    ),
    set_config('lc_monetary', saved.lc_monetary, true)
  ) IS NULL THEN NULL
  ELSE fingerprint.text
END
FROM saved
CROSS JOIN pinned
CROSS JOIN LATERAL (
  SELECT coalesce(
    string_agg(lines.line, chr(10) ORDER BY lines.line COLLATE \"C\"), ''
  ) AS text
  FROM lines
  WHERE pinned.settings IS NOT NULL
) AS fingerprint"

/// The check of a query whose rows `reader` reads, as `all`, `one` and
/// `load_optional_row` read them.
///
/// The check uses the codecs of the parameters, not their values: a query
/// that is built only for the check gives each parameter
/// `codec.get_codec_placeholder` of its codec.
///
/// ### Make the checks of the queries of a module <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/user_checks.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/boot_check.{type QueryCheck, command_check, query_check}
/// import dream_postgres/codec.{get_codec_placeholder, int, text}
/// import dream_postgres/query.{named, parameter, query}
/// import dream_postgres/row.{column, row}
///
/// /// The checks of the queries of the user module. A check uses the codec of
/// /// each parameter, not its value, so each value is a placeholder.
/// pub fn queries() -> List(QueryCheck) {
///   [
///     query("SELECT id, email FROM users WHERE id = $1")
///       |> named("user.find")
///       |> parameter(int, get_codec_placeholder(int))
///       |> query_check({
///         use id <- column(int)
///         use email <- column(text)
///         row(#(id, email))
///       }),
///     query("DELETE FROM users WHERE id = $1")
///       |> named("user.delete")
///       |> parameter(int, get_codec_placeholder(int))
///       |> command_check,
///   ]
/// }
/// ```
pub fn query_check(query: Query, reader: Row(a)) -> QueryCheck {
  QueryCheck(check: validate_rows(
    query_to_hidden(query),
    row_to_hidden(reader),
    _,
  ))
}

/// The check of a command whose rows are not read, as `affected` runs it.
///
/// ### Make the checks of the queries of a module <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/user_checks.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/boot_check.{type QueryCheck, command_check, query_check}
/// import dream_postgres/codec.{get_codec_placeholder, int, text}
/// import dream_postgres/query.{named, parameter, query}
/// import dream_postgres/row.{column, row}
///
/// /// The checks of the queries of the user module. A check uses the codec of
/// /// each parameter, not its value, so each value is a placeholder.
/// pub fn queries() -> List(QueryCheck) {
///   [
///     query("SELECT id, email FROM users WHERE id = $1")
///       |> named("user.find")
///       |> parameter(int, get_codec_placeholder(int))
///       |> query_check({
///         use id <- column(int)
///         use email <- column(text)
///         row(#(id, email))
///       }),
///     query("DELETE FROM users WHERE id = $1")
///       |> named("user.delete")
///       |> parameter(int, get_codec_placeholder(int))
///       |> command_check,
///   ]
/// }
/// ```
pub fn command_check(query: Query) -> QueryCheck {
  QueryCheck(check: validate_command(query_to_hidden(query), _))
}

/// Checks each query against the live database, as a run of the query
/// checks it, and runs none of them: the server prepares each query, then
/// its parameters' codecs are checked against the parameter types, and
/// its reader against the number and the types of the columns, enum
/// labels too. Call it at boot, so a query that no longer fits the schema
/// stops the app with a message that names the query and what changed.
///
/// The checks hold one connection for all queries, and go through no
/// interceptor, because no query runs. Each check asks the server, also for
/// a query that the statement cache of the connection holds, so a change
/// of the schema after an earlier run shows too. The error lists one error for each
/// query that fails, in order. When the pool gives no connection, the
/// error lists that one error. A connection with no database, such as the
/// connection of a recorder in playback mode, has no schema to check, so
/// the error lists one `NoDatabaseToVerify` error.
///
/// ### Check the queries at boot <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/check_database.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/boot_check.{validate_queries}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
/// import snippets/user_checks.{queries}
///
/// /// Checks each query of the app against the database, at boot.
/// pub fn check_database(
///   connection: Connection,
/// ) -> Result(Nil, List(Error(PostgresError))) {
///   validate_queries([queries()], connection)
/// }
/// ```
///
/// A failure reads, for example, `user.find: column 2 (email) is int4, and
/// the query reads it with the text codec`.
pub fn validate_queries(
  checks: List(List(QueryCheck)),
  connection: Connection,
) -> Result(Nil, List(Error(PostgresError))) {
  case
    hold(connection_to_hidden(connection), run: validate_on_held(
      _,
      flatten(checks),
    ))
  {
    Ok(outcome) -> outcome
    Error(reason) -> Error([failure(None, None, reason)])
  }
}

/// The SHA-256 hash, as 64 lower case hex digits, of the catalog facts of
/// `tables` and `types`: their columns, types, NOT NULL, defaults,
/// constraints and indexes, and the labels, fields and subtypes of the
/// types. A code generator records it when it generates a module, and
/// `validate_schema` compares it at boot. It catches what `validate_queries`
/// cannot, such as a column that lost NOT NULL.
///
/// PostgreSQL 17 and later keep the NOT NULL of a domain as a constraint,
/// and PostgreSQL 18 and later keep the NOT NULL of a column as a
/// constraint, so the hash differs between those versions. Generate the
/// modules on the major version that the app uses.
///
/// ### Compute the schema hash for a model backed by one table <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/schema_hash.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/boot_check.{load_schema_fingerprint}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
///
/// /// Compute the schema hash for a model backed by one table.
/// pub fn load_table_hash(
///   table: String,
///   connection: Connection,
/// ) -> Result(String, Error(PostgresError)) {
///   load_schema_fingerprint([table], [], connection)
/// }
/// ```
pub fn load_schema_fingerprint(
  tables: List(String),
  types: List(String),
  connection: Connection,
) -> Result(String, Error(PostgresError)) {
  query(schema_fingerprint_sql)
  |> named("dream_postgres.schema_fingerprint")
  |> parameter(array(text), tables)
  |> parameter(array(text), types)
  |> one(single(text), connection)
  |> result.map(serialize_sha256_hex)
}

/// Compares the hash of each module with the database, at boot. The error
/// lists one `SchemaChanged` error for each module whose tables or types
/// changed after it was generated, in order, or the error that stopped a
/// hash.
///
/// ### Check the schema of the models at boot <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/check_models.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/boot_check.{SchemaFingerprint, validate_schema}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
///
/// /// The schema of the user module when it was generated.
/// pub const user_schema =
///   SchemaFingerprint(
///     module: "app/models/user",
///     tables: ["public.users"],
///     types: [],
///     hash: "41437081a0c965016a4ec7e8d4f16e650be16bea5d22317d552c0e782c7e6988",
///   )
///
/// /// Stops the app at boot when the schema of a model changed after the
/// /// model was generated.
/// pub fn check_models(
///   connection: Connection,
/// ) -> Result(Nil, List(Error(PostgresError))) {
///   validate_schema([user_schema], connection)
/// }
/// ```
pub fn validate_schema(
  fingerprints: List(SchemaFingerprint),
  connection: Connection,
) -> Result(Nil, List(Error(PostgresError))) {
  case filter_map(fingerprints, find_schema_problem(_, connection)) {
    [] -> Ok(Nil)
    problems -> Error(problems)
  }
}

fn validate_on_held(
  held: HeldConnection,
  checks: List(QueryCheck),
) -> Result(Nil, List(Error(PostgresError))) {
  case lowest_layer(held) {
    DatabaseLayer(executor:) -> validate_each_query(checks, executor)
    AnsweringLayer(..) -> Error([failure(None, None, NoDatabaseToVerify)])
  }
}

fn validate_each_query(
  checks: List(QueryCheck),
  executor: Executor,
) -> Result(Nil, List(Error(PostgresError))) {
  let #(_passed, failures) =
    checks
    |> list.map(fn(query_check) { query_check.check(executor) })
    |> partition
  case failures {
    [] -> Ok(Nil)
    _ -> Error(reverse(failures))
  }
}

fn find_schema_problem(
  expected: SchemaFingerprint,
  connection: Connection,
) -> Result(Error(PostgresError), Nil) {
  case load_schema_fingerprint(expected.tables, expected.types, connection) {
    Ok(hash) if hash == expected.hash -> Error(Nil)
    Ok(_) ->
      Ok(failure(
        None,
        None,
        SchemaChanged(
          module: expected.module,
          tables: expected.tables,
          types: expected.types,
        ),
      ))
    Error(failed) -> Ok(failed)
  }
}

fn serialize_sha256_hex(canonical: String) -> String {
  crypto.hash(Sha256, from_string(canonical))
  |> base16_encode
  |> lowercase
}
