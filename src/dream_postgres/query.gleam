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
////   user_id: Int,
////   title: String,
////   connection: Connection,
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
///
/// ### List every user <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/list_users.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
/// import dream_postgres/query.{all, query}
/// import snippets/user_row.{type User, user_row}
///
/// /// Gives every user, in the order of their ids.
/// pub fn list_users(
///   connection: Connection,
/// ) -> Result(List(User), Error(PostgresError)) {
///   "SELECT id, email, name FROM users ORDER BY id"
///   |> query
///   |> all(user_row(), connection)
/// }
/// ```
pub fn query(sql: String) -> Query {
  definition.query(sql)
  |> Query
}

/// Adds the next parameter: the first call gives `$1`, the next `$2`.
///
/// ### Give an array parameter <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/existing_post_ids.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/codec.{array, int}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
/// import dream_postgres/query.{all, parameter, query}
/// import dream_postgres/row.{single}
///
/// /// The ids of the list that a post has.
/// pub fn existing_post_ids(
///   ids: List(Int),
///   connection: Connection,
/// ) -> Result(List(Int), Error(PostgresError)) {
///   "SELECT id FROM posts WHERE id = any($1) ORDER BY id"
///   |> query
///   |> parameter(array(int), ids)
///   |> all(single(int), connection)
/// }
/// ```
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
/// import dream_postgres/query.{add_secret_parameter, named, one, parameter, query}
/// import dream_postgres/row.{single}
///
/// /// Checks a password against its stored SHA-256 hash in hex. The password
/// /// is a secret parameter, so a recording of this query never holds it.
/// pub fn password_matches(
///   password: String,
///   stored_hash: String,
///   connection: Connection,
/// ) -> Result(Bool, Error(PostgresError)) {
///   "SELECT encode(sha256(convert_to($1, 'UTF8')), 'hex') = $2"
///   |> query
///   |> named("password.matches")
///   |> add_secret_parameter(text, password)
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
///
/// ### A named query <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/named_query.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/codec.{int, text}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
/// import dream_postgres/query.{named, one, parameter, query}
/// import dream_postgres/row.{single}
///
/// /// The span of this query is named `user.find_by_email`.
/// pub fn find_user_id(
///   email: String,
///   connection: Connection,
/// ) -> Result(Int, Error(PostgresError)) {
///   query("SELECT id FROM users WHERE email = $1")
///   |> named("user.find_by_email")
///   |> parameter(text, email)
///   |> one(single(int), connection)
/// }
/// ```
pub fn named(query: Query, name: String) -> Query {
  query.hidden
  |> definition.named(name)
  |> Query
}

/// Runs a query and reads every row.
///
/// ### List every user <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/list_users.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
/// import dream_postgres/query.{all, query}
/// import snippets/user_row.{type User, user_row}
///
/// /// Gives every user, in the order of their ids.
/// pub fn list_users(
///   connection: Connection,
/// ) -> Result(List(User), Error(PostgresError)) {
///   "SELECT id, email, name FROM users ORDER BY id"
///   |> query
///   |> all(user_row(), connection)
/// }
/// ```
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
///
/// ### A query with no name <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/unnamed_query.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/codec.{int}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
/// import dream_postgres/query.{one, query}
/// import dream_postgres/row.{single}
///
/// /// This query has no name, so its span is named after the operation and
/// /// the database, for example `SELECT app`.
/// pub fn count_users(
///   connection: Connection,
/// ) -> Result(Int, Error(PostgresError)) {
///   query("SELECT count(*) FROM users")
///   |> one(single(int), connection)
/// }
/// ```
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
///
/// ### Find a user by email <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/find_user.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/codec.{text}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
/// import dream_postgres/query.{load_optional_row, named, parameter, query}
/// import gleam/option.{type Option}
/// import snippets/user_row.{type User, user_row}
///
/// /// Finds the user with an email, if there is one.
/// pub fn find_user(
///   email: String,
///   connection: Connection,
/// ) -> Result(Option(User), Error(PostgresError)) {
///   "SELECT id, email, name FROM users WHERE email = $1"
///   |> query
///   |> named("user.find")
///   |> parameter(text, email)
///   |> load_optional_row(user_row(), connection)
/// }
/// ```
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
///
/// ### Rename a user <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/rename_user.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/codec.{int, text}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
/// import dream_postgres/query.{affected, parameter, query}
///
/// /// Gives the user a new name, and gives the number of rows that changed:
/// /// 0 when no user has the id.
/// pub fn rename_user(
///   user_id: Int,
///   name: String,
///   connection: Connection,
/// ) -> Result(Int, Error(PostgresError)) {
///   "UPDATE users SET name = $1 WHERE id = $2"
///   |> query
///   |> parameter(text, name)
///   |> parameter(int, user_id)
///   |> affected(connection)
/// }
/// ```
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
///
/// ### Make the tables <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/create_tables.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/pool.{type Connection}
/// import dream_postgres/query.{run_sql}
///
/// /// Makes the tables of the examples: users, and the accounts of users.
/// pub fn create_tables(
///   connection: Connection,
/// ) -> Result(Nil, Error(PostgresError)) {
///   "
///   CREATE TABLE users (
///     id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
///     email text NOT NULL UNIQUE,
///     name text NOT NULL
///   );
///   CREATE TABLE accounts (
///     id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
///     user_id bigint NOT NULL REFERENCES users (id),
///     balance bigint NOT NULL DEFAULT 0
///   );
///   "
///   |> run_sql(connection)
/// }
/// ```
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
