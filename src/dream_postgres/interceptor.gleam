//// Interceptors: functions that every query and `run_sql` call of a connection
//// goes through, in the order they were added to the config.
////
//// An interceptor gets the request and `next`, the rest of the chain. It
//// can change the request, change or replace the outcome, answer without
//// the database, refuse, or only watch.
////
//// ### Two interceptors <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/request_tagging.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
////
//// ```gleam
//// import dream_postgres/interceptor.{type Outcome, type Request, Request}
//// import gleam/io.{println}
//// import gleam/option.{unwrap}
//// import gleam/order.{Eq, Gt, Lt}
//// import gleam/time/duration.{compare, milliseconds}
//// import gleam/time/timestamp.{difference, system_time}
////
//// /// Puts a comment in front of the SQL, so that `pg_stat_activity` and the
//// /// server log show which app sent it.
//// pub fn tag_with_app_name(
////   request: Request,
////   next: fn(Request) -> Outcome,
//// ) -> Outcome {
////   next(Request(..request, sql: "/* billing */ " <> request.sql))
//// }
////
//// /// Prints the name of each request that took more than 500 milliseconds,
//// /// or its SQL when it has no name.
//// pub fn log_slow_queries(
////   request: Request,
////   next: fn(Request) -> Outcome,
//// ) -> Outcome {
////   let started = system_time()
////   let outcome = next(request)
////   let elapsed = difference(started, system_time())
////   case compare(elapsed, milliseconds(500)) {
////     Gt -> println("slow query: " <> unwrap(request.name, request.sql))
////     Lt | Eq -> Nil
////   }
////   outcome
//// }
//// ```
////
//// The last `next` prepares the SQL of the request, checks the parameters
//// and the row reader against the prepared statement, and runs it. So a
//// changed query is still checked before it runs. The outcome of the chain,
//// also an outcome that an interceptor made, goes through the same row
//// reader and the same error mapping as a real one: a simulated deadlock
//// is `Retry`, and in a transaction it rolls the transaction back.

import dream_postgres/codec.{
  type Codec, type Field, codec_to_hidden, field_to_hidden, get_codec_name,
  hidden_to_field,
}
import dream_postgres/error.{
  type Reason, ClosedByServer, ConnectionLost, ErrorSeverity, InterceptorFailed,
  QueryTimeout, Server, ServerError,
}
import dream_postgres/internal/codec/codec_type.{
  type ReadIssue, NamedPart, NotSameType, SecretValue,
}
import dream_postgres/internal/copy/request.{
  RecordedRows, copy_rows, get_next_row,
}
import dream_postgres/internal/query/definition.{
  type WrittenParameters, format_codec_name, read, serialize_values,
}
import dream_postgres/raw.{
  type Cell, type ColumnDescription, type CommandResult,
  type StatementDescription, type TypeDescription, Base, ColumnDescription,
  CommandResult, StatementDescription, TypeDescription,
}
import dream_postgres/sql_state.{type SqlState}
import dream_postgres/table.{type Table}
import gleam/int.{parse, to_string}
import gleam/list.{index_map, last, length, map2, try_map}
import gleam/option.{type Option, None, Some}
import gleam/result.{map_error, try, unwrap}
import gleam/string.{split}

/// A function of the request and the rest of the chain.
pub type Interceptor =
  fn(Request, fn(Request) -> Outcome) -> Outcome

/// What the app asked for, before the SQL is prepared.
pub type Request {
  /// Carries a statement or COPY operation through the interceptor chain.
  Request(
    /// The SQL text.
    sql: String,
    /// The name that `query.named` gave the query, if any.
    name: Option(String),
    /// The parameters with their codecs, `$1` first. A `run_sql` call has none.
    parameters: List(Parameter),
    /// Whether the SQL is one statement with parameters or a `run_sql` call.
    kind: RequestKind,
  )
}

/// A parameter of a request: its codec and its value, as
/// `codec.field(codec.int, 7)` makes it.
pub type Parameter =
  Field

/// Why `deserialize_parameter` could not read a parameter.
pub type ParameterReadError {
  /// The parameter is secret, as `query.add_secret_parameter` gave it. An
  /// interceptor never reads a secret value.
  SecretParameter(codec_name: String)
  /// The parameter is not of the codec's type: `field_codec` wrote it, and
  /// `read_codec` reads another type.
  DifferentType(field_codec: String, read_codec: String)
  /// The codec reads through text, as `custom` and `enum` do, and the
  /// parameter's text could not be written or parsed.
  UnreadableText(read_codec: String, reason: String)
  /// The codec is a composite codec whose reader reads a part with
  /// `get_column_named`. A composite parameter's parts have no names before
  /// the server describes the type, so read them with `column`.
  NamedPartNotReadable(read_codec: String, name: String)
}

/// How a request runs.
pub type RequestKind {
  /// One statement, prepared and run with its parameters: the requests of
  /// `all`, `one`, `load_optional_row` and `affected`.
  Statement
  /// SQL that runs with the simple query protocol: the requests of
  /// `query.run_sql`, and the `BEGIN`, `COMMIT`, `ROLLBACK` and
  /// savepoint commands of a transaction.
  Sql
  /// A binary `COPY ... FROM STDIN` of `copy.run_copy_from`: the
  /// SQL of the request is the COPY, and the rows are made from the rows
  /// of the app one at a time, when they are sent.
  CopyFrom(table: Table, columns: List(String), rows: RowFeed)
  /// A binary `COPY (...) TO STDOUT` of `copy.run_copy_to`: the SQL
  /// of the request is the query inside the COPY.
  CopyTo
}

/// The rows of a `CopyFrom` request.
pub opaque type RowFeed {
  RowFeed(hidden: request.RowFeed)
}

/// The rows of a `CopyToAnswer`: where they come from, and the watchers
/// that see each of them.
pub opaque type CopyRows {
  CopyRows(hidden: request.CopyRows)
}

/// The hidden rows inside the copy rows, for the modules of this package.
@internal
pub fn copy_rows_to_hidden(rows: CopyRows) -> request.CopyRows {
  rows.hidden
}

/// The copy rows of hidden rows, for the modules of this package.
@internal
pub fn hidden_to_copy_rows(hidden: request.CopyRows) -> CopyRows {
  CopyRows(hidden:)
}

/// The outcome of a request: the answer, or why there is none.
pub type Outcome =
  Result(Answer, Reason)

/// The answer to a request. It holds all that the row reader needs, so an
/// answer that no database gave reads the same as one that a database
/// gave.
///
/// Its cells, command results, statement descriptions and type
/// descriptions are the types of `dream_postgres/raw`, so an interceptor
/// can build an answer or change one.
pub type Answer {
  /// The answer to a `Statement`: the description of the prepared
  /// statement, the type of each of its columns with the types of their
  /// parts, and the rows, in cells, with the command tag.
  StatementAnswer(
    description: StatementDescription(String),
    types: List(TypeDescription),
    result: CommandResult,
  )
  /// The answer to a `Sql`: the result of each statement, in order.
  SqlAnswer(results: List(CommandResult))
  /// The answer to a `CopyFrom`: the number of rows stored.
  CopyFromAnswer(count: Int)
  /// The answer to a `CopyTo`: the description of the query, the type of
  /// each of its columns with the types of their parts, and its rows. The
  /// rows are read one at a time after the reader of the COPY is checked.
  CopyToAnswer(
    description: StatementDescription(String),
    types: List(TypeDescription),
    rows: CopyRows,
  )
}

/// A result column of an answer that `rows` makes: its name and the name
/// of its PostgreSQL base type, such as `int4` or `text`.
pub type Column {
  /// Pairs an answer column's name with the PostgreSQL type used to encode it.
  Column(name: String, type_name: String)
}

/// The description, the types and the written cells of the rows of an
/// answer that `rows` or `copy_to_rows` makes.
type WrittenAnswer {
  WrittenAnswer(
    description: StatementDescription(String),
    types: List(TypeDescription),
    rows: List(List(Cell)),
  )
}

/// The value of a parameter, read with the codec it was written with, or
/// with another codec of the same Gleam type. A codec of another type is
/// an error, never a value of the wrong type. A `custom` or `enum` codec
/// reads the text form of a parameter of a `custom` or `enum` codec. A
/// composite codec reads a parameter of its own type through the fields
/// that its `write` function gives, with `column` or `get_column_at`.
///
/// ### Answer one user without the database <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/answer_user_seven.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/codec.{type Field, field, int, text}
/// import dream_postgres/interceptor.{
///   type Outcome, type Request, DifferentType, NamedPartNotReadable,
///   SecretParameter, UnreadableText, column, deserialize_parameter, rows,
/// }
/// import gleam/option.{Some}
///
/// /// Answers `user.find` for the user 7 without the database. Every other
/// /// request goes on to the database.
/// pub fn answer_user_seven(
///   request: Request,
///   next: fn(Request) -> Outcome,
/// ) -> Outcome {
///   case request.name, request.parameters {
///     Some("user.find"), [id] -> answer_user(id, request, next)
///     _, _ -> next(request)
///   }
/// }
///
/// fn answer_user(
///   id: Field,
///   request: Request,
///   next: fn(Request) -> Outcome,
/// ) -> Outcome {
///   case deserialize_parameter(id, int) {
///     Ok(7) -> rows([column("email", "text")], [[field(text, "ada@example.com")]])
///     // Secret or unreadable parameters must go to the real database.
///     Ok(_)
///     | Error(SecretParameter(..))
///     | Error(DifferentType(..))
///     | Error(UnreadableText(..))
///     | Error(NamedPartNotReadable(..)) -> next(request)
///   }
/// }
/// ```
pub fn deserialize_parameter(
  parameter: Parameter,
  codec: Codec(a),
) -> Result(a, ParameterReadError) {
  parameter
  |> field_to_hidden
  |> read(codec_to_hidden(codec))
  |> map_error(parameter_read_error(parameter, codec, _))
}

/// The hidden rows inside the row feed, for the modules of this package.
@internal
pub fn row_feed_to_hidden(rows: RowFeed) -> request.RowFeed {
  rows.hidden
}

/// The row feed of hidden rows, for the modules of this package.
@internal
pub fn hidden_to_row_feed(hidden: request.RowFeed) -> RowFeed {
  RowFeed(hidden:)
}

/// The fields of the next row of a `CopyFrom` and the feed of the rows
/// after it, or `None` after the last row. Each read makes the rows again
/// from the rows of the app, so reading the rows does not use them up: the
/// COPY still sends every row.
///
/// ### Count the rows of a COPY <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/count_copied_rows.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/interceptor.{
///   type Outcome, type Request, type RowFeed, CopyFrom, CopyFromAnswer, CopyTo,
///   Sql, Statement, get_next_copy_row,
/// }
/// import gleam/option.{None, Some}
///
/// /// Stores nothing: answers each `copy_from` with the number of its rows.
/// pub fn count_copied_rows(
///   request: Request,
///   next: fn(Request) -> Outcome,
/// ) -> Outcome {
///   case request.kind {
///     CopyFrom(rows:, ..) -> Ok(CopyFromAnswer(count: count_rows(rows, 0)))
///     Statement | Sql | CopyTo -> next(request)
///   }
/// }
///
/// fn count_rows(rows: RowFeed, counted: Int) -> Int {
///   case get_next_copy_row(rows) {
///     Some(#(_fields, rest)) -> count_rows(rest, counted + 1)
///     None -> counted
///   }
/// }
/// ```
pub fn get_next_copy_row(rows: RowFeed) -> Option(#(List(Field), RowFeed)) {
  case get_next_row(rows.hidden) {
    Some(#(values, rest)) ->
      Some(#(list.map(values, hidden_to_field), RowFeed(hidden: rest)))
    None -> None
  }
}

/// A result column for `rows`.
///
/// ### Answer a query with rows <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/answer_with_two_posts.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/codec.{field, int, text}
/// import dream_postgres/interceptor.{type Outcome, type Request, column, rows}
/// import gleam/option.{None, Some}
///
/// pub fn answer_with_two_posts(
///   request: Request,
///   next: fn(Request) -> Outcome,
/// ) -> Outcome {
///   case request.name {
///     Some("post.list") ->
///       rows([column("id", "int4"), column("title", "text")], [
///         [field(int, 1), field(text, "First")],
///         [field(int, 2), field(text, "Second")],
///       ])
///     Some(_) | None -> next(request)
///   }
/// }
/// ```
pub fn column(name: String, type_name: String) -> Column {
  Column(name:, type_name:)
}

/// An answer of rows, with no database: each row gives one field for each
/// column, in order. Each field is checked against the type of its column
/// and written with its codec, as a parameter is. The command tag is
/// `SELECT` and the number of rows.
///
/// ### Answer a query with rows <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/answer_with_two_posts.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/codec.{field, int, text}
/// import dream_postgres/interceptor.{type Outcome, type Request, column, rows}
/// import gleam/option.{None, Some}
///
/// pub fn answer_with_two_posts(
///   request: Request,
///   next: fn(Request) -> Outcome,
/// ) -> Outcome {
///   case request.name {
///     Some("post.list") ->
///       rows([column("id", "int4"), column("title", "text")], [
///         [field(int, 1), field(text, "First")],
///         [field(int, 2), field(text, "Second")],
///       ])
///     Some(_) | None -> next(request)
///   }
/// }
/// ```
pub fn rows(columns: List(Column), values: List(List(Field))) -> Outcome {
  use written <- result.map(serialize_answer_rows(columns, values))
  let count = length(written.rows)
  StatementAnswer(
    description: written.description,
    types: written.types,
    result: CommandResult(
      rows: written.rows,
      tag: "SELECT " <> to_string(count),
      count:,
    ),
  )
}

/// An answer to a `CopyTo` with these rows, with no database: the COPY TO
/// twin of `rows`. Each row gives one field for each column, in order, and
/// each field is checked against the type of its column and written with
/// its codec.
///
/// ### Answer a COPY TO with rows <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/answer_user_export.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/codec.{field, int, nullable, text}
/// import dream_postgres/interceptor.{
///   type Outcome, type Request, CopyFrom, CopyTo, Sql, Statement, column,
///   copy_to_rows,
/// }
/// import gleam/option.{None, Some}
///
/// pub fn answer_user_export(
///   request: Request,
///   next: fn(Request) -> Outcome,
/// ) -> Outcome {
///   case request.kind {
///     CopyTo ->
///       copy_to_rows([column("id", "int4"), column("email", "text")], [
///         [field(int, 1), field(nullable(text), Some("ada@example.com"))],
///         [field(int, 2), field(nullable(text), None)],
///       ])
///     Statement | Sql | CopyFrom(..) -> next(request)
///   }
/// }
/// ```
pub fn copy_to_rows(
  columns: List(Column),
  values: List(List(Field)),
) -> Outcome {
  use written <- result.map(serialize_answer_rows(columns, values))
  CopyToAnswer(
    description: written.description,
    types: written.types,
    rows: copy_rows(RecordedRows(rows: written.rows, ending: Ok(Nil)), [])
      |> hidden_to_copy_rows,
  )
}

/// An answer of a command with no rows and its tag, with no database. The
/// row count is the last number of the tag, or 0 when the tag ends with no
/// number.
///
/// ### Answer a command with its tag <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/answer_three_updates.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/interceptor.{type Outcome, type Request, command}
/// import gleam/option.{None, Some}
///
/// pub fn answer_three_updates(
///   request: Request,
///   next: fn(Request) -> Outcome,
/// ) -> Outcome {
///   case request.name {
///     // `affected` reads this answer as 3.
///     Some("user.deactivate_all") -> command("UPDATE 3")
///     Some(_) | None -> next(request)
///   }
/// }
/// ```
pub fn command(tag: String) -> Outcome {
  let count =
    split(tag, " ")
    |> last
    |> try(parse)
    |> unwrap(0)
  Ok(StatementAnswer(
    description: StatementDescription(parameters: [], columns: []),
    types: [],
    result: CommandResult(rows: [], tag:, count:),
  ))
}

/// The failure of a server error with the SQLSTATE and the message, as if
/// PostgreSQL had sent it. It maps as a real one: `DeadlockDetected` is
/// `Retry`, and `UniqueViolation` is `Conflict`.
///
/// ### Simulate a deadlock <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/simulate_deadlock.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/interceptor.{
///   type Outcome, type Request, create_server_error,
/// }
/// import dream_postgres/sql_state.{DeadlockDetected}
/// import gleam/option.{None, Some}
///
/// pub fn simulate_deadlock(
///   request: Request,
///   next: fn(Request) -> Outcome,
/// ) -> Outcome {
///   case request.name {
///     Some("account.transfer") ->
///       Error(create_server_error(DeadlockDetected, "deadlock detected"))
///     Some(_) | None -> next(request)
///   }
/// }
/// ```
pub fn create_server_error(sql_state: SqlState, message: String) -> Reason {
  Server(
    ServerError(
      severity: ErrorSeverity,
      sql_state:,
      message:,
      detail: None,
      hint: None,
      position: None,
      internal_position: None,
      internal_query: None,
      context: None,
      schema: None,
      table: None,
      column: None,
      data_type: None,
      constraint: None,
      file: None,
      line: None,
      routine: None,
      localized_severity: "ERROR",
      other_fields: [],
    ),
  )
}

/// The failure of a connection that the server closed during the query.
/// It is `Unavailable`.
///
/// ### Simulate a lost connection <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/simulate_lost_connection.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/interceptor.{type Outcome, type Request, connection_lost}
/// import gleam/option.{None, Some}
///
/// pub fn simulate_lost_connection(
///   request: Request,
///   next: fn(Request) -> Outcome,
/// ) -> Outcome {
///   case request.name {
///     Some("report.build") -> Error(connection_lost())
///     Some(_) | None -> next(request)
///   }
/// }
/// ```
pub fn connection_lost() -> Reason {
  ConnectionLost(ClosedByServer)
}

/// The failure of a query that did not finish before its deadline, and
/// that runs no more on the server. It is `Timeout`.
///
/// ### Simulate a timeout <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/simulate_timeout.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/interceptor.{type Outcome, type Request, timeout}
/// import gleam/option.{None, Some}
///
/// pub fn simulate_timeout(
///   request: Request,
///   next: fn(Request) -> Outcome,
/// ) -> Outcome {
///   case request.name {
///     Some("report.build") -> Error(timeout())
///     Some(_) | None -> next(request)
///   }
/// }
/// ```
pub fn timeout() -> Reason {
  QueryTimeout(stopped_on_server: True)
}

/// The failure of a request that the interceptor refused, with its own
/// reason. It is `Failed`, and the request never reaches the database.
///
/// ### Refuse a request <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/refuse_deletes.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/interceptor.{type Outcome, type Request, refuse}
/// import gleam/option.{None, Some}
///
/// pub fn refuse_deletes(
///   request: Request,
///   next: fn(Request) -> Outcome,
/// ) -> Outcome {
///   case request.name {
///     Some("user.delete") -> Error(refuse("the connection is read only"))
///     Some(_) | None -> next(request)
///   }
/// }
/// ```
pub fn refuse(reason: String) -> Reason {
  InterceptorFailed(reason:)
}

fn parameter_read_error(
  parameter: Parameter,
  codec: Codec(a),
  issue: ReadIssue,
) -> ParameterReadError {
  let field_codec = format_codec_name(field_to_hidden(parameter))
  create_read_failure(issue, field_codec, codec)
}

/// Writes each row of an answer with the codecs of its fields, checked
/// against the base type of each column.
fn serialize_answer_rows(
  columns: List(Column),
  values: List(List(Field)),
) -> Result(WrittenAnswer, Reason) {
  let types = index_map(columns, get_column_type)
  use rows <- result.map(
    try_map(values, fn(row_values) { serialize_answer_row(row_values, types) }),
  )
  WrittenAnswer(
    description: StatementDescription(
      parameters: [],
      columns: map2(columns, types, column_description),
    ),
    types:,
    rows:,
  )
}

/// The base type of the column at `index`, numbered from 1.
fn get_column_type(result_column: Column, index: Int) -> TypeDescription {
  TypeDescription(
    id: index + 1,
    schema: "pg_catalog",
    name: result_column.type_name,
    kind: Base,
  )
}

/// The description of a column of an answer, with its type.
fn column_description(
  result_column: Column,
  description: TypeDescription,
) -> ColumnDescription(String) {
  ColumnDescription(
    name: result_column.name,
    type_id: description.id,
    type_modifier: -1,
    table_id: 0,
    column_number: 0,
  )
}

/// The cells of one row of an answer, each field written for the type of
/// its column. Each column type is a base type, which has no parts to look
/// up.
fn serialize_answer_row(
  row_values: List(Field),
  types: List(TypeDescription),
) -> Result(List(Cell), Reason) {
  row_values
  |> list.map(field_to_hidden)
  |> serialize_values(types, fn(_type_id) { Error(Nil) })
  |> result.map(get_written_values)
}

fn get_written_values(written: WrittenParameters) {
  written.values
}

fn create_read_failure(issue: ReadIssue, field_codec: String, codec: Codec(a)) {
  case issue {
    SecretValue -> SecretParameter(codec_name: field_codec)
    NotSameType ->
      DifferentType(field_codec:, read_codec: get_codec_name(codec))
    codec_type.UnreadableText(reason:) ->
      UnreadableText(read_codec: get_codec_name(codec), reason:)
    NamedPart(name:) ->
      NamedPartNotReadable(read_codec: get_codec_name(codec), name:)
  }
}
