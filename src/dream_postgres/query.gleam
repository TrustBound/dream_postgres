//// Queries: build one with its parameters, run it, and read its rows.
////
//// ### Create a post <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/posts.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
////
//// ```gleam
//// import dream_errors.{type Error}
//// import dream_postgres/codec.{int, text}
//// import dream_postgres/error.{type PostgresError}
//// import dream_postgres/pool.{type Connection}
//// import dream_postgres/query.{named, one, parameter, query}
//// import dream_postgres/row.{type Row, column, row}
////
//// pub type Post {
////   Post(id: Int, user_id: Int, title: String)
//// }
////
//// /// Reads the columns id, user_id and title, in this order, into a Post.
//// pub fn post_row() -> Row(Post) {
////   use id <- column(int)
////   use user_id <- column(int)
////   use title <- column(text)
////   row(Post(id:, user_id:, title:))
//// }
////
//// pub fn create(
////   connection: Connection,
////   user_id: Int,
////   title: String,
//// ) -> Result(Post, Error(PostgresError)) {
////   "INSERT INTO posts (user_id, title) VALUES ($1, $2)
//// RETURNING id, user_id, title"
////   |> query
////   |> named("post.create")
////   |> parameter(int, user_id)
////   |> parameter(text, title)
////   |> one(post_row(), connection)
//// }
//// ```

import dream_errors.{type Error}
import dream_postgres/codec.{
  type Codec, type Field, codec_to_hidden, hidden_to_field,
}
import dream_postgres/error.{type PostgresError}
import dream_postgres/interceptor.{type Interceptor}
import dream_postgres/internal/error/failure.{failure}
import dream_postgres/internal/pool/connection_state.{
  get_chain_of, hold, lowest_layer, run_held_sql, secret_free_error,
}
import dream_postgres/internal/query/definition.{values}
import dream_postgres/internal/query/runner.{type LowestLayer}
import dream_postgres/pool.{type Connection, connection_to_hidden}
import dream_postgres/row.{type Row, row_to_hidden}
import gleam/list.{map}
import gleam/option.{type Option, None, Some}
import gleam/result.{flatten, map_error, replace}

/// A query: the SQL, its parameters, and an optional name.
pub opaque type Query {
  Query(hidden: definition.Query)
}

/// Gets the SQL of a query.
///
/// Returns the SQL as `query` was given it, with no parameter value.
///
/// ### Log the SQL of a query <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/query_sql_line.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/query.{type Query, get_statement_sql}
///
/// /// A log line with the SQL of a query. It holds no parameter value.
/// pub fn format_sql_line(query: Query) -> String {
///   "sql: " <> get_statement_sql(query)
/// }
/// ```
pub fn get_statement_sql(query: Query) -> String {
  definition.sql(query.hidden)
}

/// Gets the name that `named` gave a query.
///
/// Returns `None` for a query with no name.
///
/// ### Label a query for a metric <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/query_label.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/query.{type Query, get_statement_name}
/// import gleam/option.{None, Some}
///
/// /// The name of a query for a metric, or "unnamed" for a query with no name.
/// pub fn format_query_label(query: Query) -> String {
///   case get_statement_name(query) {
///     Some(name) -> name
///     None -> "unnamed"
///   }
/// }
/// ```
pub fn get_statement_name(query: Query) -> Option(String) {
  definition.name(query.hidden)
}

/// Gets the parameters of a query.
///
/// Returns them in order, `$1` first, and an empty list for a query with
/// none.
///
/// ### Count the parameters of a query <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/query_parameter_count.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/query.{type Query, get_statement_parameters}
/// import gleam/list.{length}
///
/// /// The number of parameters of a query.
/// pub fn get_parameter_count(query: Query) -> Int {
///   length(get_statement_parameters(query))
/// }
/// ```
pub fn get_statement_parameters(query: Query) -> List(Field) {
  query.hidden
  |> values
  |> map(hidden_to_field)
}

/// The hidden query inside the query, for the modules of this package.
@internal
pub fn query_to_hidden(query: Query) -> definition.Query {
  query.hidden
}

/// A query of the SQL, with no parameters yet.
pub fn query(sql: String) -> Query {
  definition.query(sql)
  |> Query
}

/// Adds the next parameter: the first call gives `$1`, the next `$2`.
pub fn parameter(query: Query, codec: Codec(a), value: a) -> Query {
  query.hidden
  |> definition.parameter(codec_to_hidden(codec), value)
  |> Query
}

/// Adds the next parameter as `parameter` does, and marks it secret, for
/// a value such as a password or a token. A live run sends it as any other
/// parameter. A recorder never saves its value: the recording keeps only
/// its codec, and playback takes any value with that codec at that
/// position. `string.inspect` of the request that an interceptor gets
/// shows the parameter as `Secret`, never its value.
///
/// ### Check a password against its hash <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/password_check.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/codec.{bool, text}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
/// import dream_postgres/query.{named, one, parameter, query, secret_parameter}
/// import dream_postgres/row.{single}
///
/// /// Checks a password against its stored SHA-256 hash in hex. The password
/// /// is a secret parameter, so a recording of this query never holds it.
/// pub fn password_matches(
///   connection: Connection,
///   password: String,
///   stored_hash: String,
/// ) -> Result(Bool, Error(PostgresError)) {
///   "SELECT encode(sha256(convert_to($1, 'UTF8')), 'hex') = $2"
///   |> query
///   |> named("password.matches")
///   |> secret_parameter(text, password)
///   |> parameter(text, stored_hash)
///   |> one(single(bool), connection)
/// }
/// ```
pub fn add_secret_parameter(query: Query, codec: Codec(a), value: a) -> Query {
  query.hidden
  |> definition.add_secret_parameter(codec_to_hidden(codec), value)
  |> Query
}

/// Gives the query a name, which errors and logs show with the SQL.
pub fn named(query: Query, name: String) -> Query {
  query.hidden
  |> definition.named(name)
  |> Query
}

/// Runs a query and reads every row.
pub fn all(
  query: Query,
  reader: Row(a),
  connection: Connection,
) -> Result(List(a), Error(PostgresError)) {
  use executor, interceptors <- run_with_executor(query, connection)
  runner.all(query.hidden, row_to_hidden(reader), executor, interceptors)
}

/// Runs a query that gives exactly one row, and reads it. No row is
/// `NotFound` with the reason `NoRows` in its cause, and more than one row
/// is `Failed`.
pub fn one(
  query: Query,
  reader: Row(a),
  connection: Connection,
) -> Result(a, Error(PostgresError)) {
  use executor, interceptors <- run_with_executor(query, connection)
  runner.one(query.hidden, row_to_hidden(reader), executor, interceptors)
}

/// Runs a query that gives at most one row, and reads it. More than one
/// row is `Failed`.
pub fn load_optional_row(
  query: Query,
  reader: Row(a),
  connection: Connection,
) -> Result(Option(a), Error(PostgresError)) {
  use executor, interceptors <- run_with_executor(query, connection)
  runner.load_optional_row(
    query.hidden,
    row_to_hidden(reader),
    executor,
    interceptors,
  )
}

/// Runs a command and gives the row count of its tag, for example 3 for
/// `UPDATE 3`.
pub fn affected(
  query: Query,
  connection: Connection,
) -> Result(Int, Error(PostgresError)) {
  use executor, interceptors <- run_with_executor(query, connection)
  runner.affected(query.hidden, executor, interceptors)
}

/// Runs SQL with the simple query protocol, for example several
/// statements at once, or a statement that has no parameters and no
/// result to read. The rows of the statements are not read. Outside a
/// transaction, the statements of one call run as one transaction, unless
/// the SQL has its own `BEGIN` or `COMMIT`.
pub fn run_sql(
  sql: String,
  connection: Connection,
) -> Result(Nil, Error(PostgresError)) {
  hold(connection_to_hidden(connection), run: run_held_sql(_, sql))
  |> map_error(failure(None, Some(sql), _))
  |> flatten
  |> map_error(secret_free_error(_, connection_to_hidden(connection)))
  |> replace(Nil)
}

fn run_with_executor(
  query: Query,
  connection: Connection,
  run body: fn(LowestLayer, List(Interceptor)) ->
    Result(a, Error(PostgresError)),
) -> Result(a, Error(PostgresError)) {
  hold(connection_to_hidden(connection), run: run_on_held(_, body))
  |> map_error(failure(
    definition.name(query.hidden),
    Some(definition.sql(query.hidden)),
    _,
  ))
  |> flatten
  |> map_error(secret_free_error(_, connection_to_hidden(connection)))
}

fn run_on_held(held, body) {
  body(lowest_layer(held), get_chain_of(held))
}
