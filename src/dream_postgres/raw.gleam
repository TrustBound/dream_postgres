//// The values of an answer as PostgreSQL sends them: the cells of each
//// row, the command tag, the description of a prepared statement and of
//// its columns, and the types of the columns.
////
//// An interceptor gets and gives these values in its `Answer`, and a
//// recording holds them. Dream Postgres never decodes a cell on its way:
//// a cell holds the bytes that the server sent, or that a codec wrote, and
//// the codecs of the row reader turn them into Gleam values. So an answer
//// that an interceptor builds or changes is read in the same way as an
//// answer of the database.
////
//// A `run_sql` call and the `BEGIN` and `COMMIT` of a transaction need a
//// `SqlAnswer`, with one `CommandResult` for each statement:
////
//// ### Answer the commands of a transaction <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/answer_transaction_commands.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
////
//// ```gleam
//// import dream_postgres/interceptor.{type Outcome, type Request, Sql, SqlAnswer}
//// import dream_postgres/raw.{CommandResult}
////
//// /// Answers the `BEGIN` and the `COMMIT` of a transaction, so a test of the
//// /// transaction needs no database.
//// pub fn answer_transaction_commands(
////   request: Request,
////   next: fn(Request) -> Outcome,
//// ) -> Outcome {
////   case request.kind, request.sql {
////     Sql, "BEGIN" ->
////       Ok(SqlAnswer([CommandResult(rows: [], tag: "BEGIN", count: 0)]))
////     Sql, "COMMIT" ->
////       Ok(SqlAnswer([CommandResult(rows: [], tag: "COMMIT", count: 0)]))
////     _, _ -> next(request)
////   }
//// }
//// ```
////
//// An interceptor can change the answer of the database before the row
//// reader reads it:
////
//// ### Hide the first column <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/hide_first_column.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
////
//// ```gleam
//// import dream_postgres/interceptor.{
////   type Answer, type Outcome, type Request, CopyFromAnswer, CopyToAnswer,
////   SqlAnswer, StatementAnswer,
//// }
//// import dream_postgres/raw.{type Cell, CommandResult, Null}
//// import gleam/list
//// import gleam/result
////
//// /// Gives NULL in place of the first column of each row that the database
//// /// sends.
//// pub fn hide_first_column(
////   request: Request,
////   next: fn(Request) -> Outcome,
//// ) -> Outcome {
////   next(request)
////   |> result.map(with_first_column_hidden)
//// }
////
//// fn with_first_column_hidden(answer: Answer) -> Answer {
////   case answer {
////     StatementAnswer(description:, types:, result: command_result) ->
////       StatementAnswer(
////         description:,
////         types:,
////         result: CommandResult(
////           ..command_result,
////           rows: list.map(command_result.rows, hide_first_cell),
////         ),
////       )
////     SqlAnswer(..) | CopyFromAnswer(..) | CopyToAnswer(..) -> answer
////   }
//// }
////
//// fn hide_first_cell(row: List(Cell)) -> List(Cell) {
////   case row {
////     [_first, ..rest] -> [Null, ..rest]
////     [] -> []
////   }
//// }
//// ```

/// One value of a parameter or of a row, in the bytes that go between
/// Dream Postgres and PostgreSQL.
pub type Cell {
  /// The binary form of the value's type.
  Binary(bytes: BitArray)
  /// The text form of the value's type, as UTF-8 bytes.
  Text(bytes: BitArray)
  /// SQL NULL.
  Null
}

/// What PostgreSQL said about one parameter of a prepared statement.
pub type ParameterDescription {
  /// Identifies the PostgreSQL type expected at one parameter position.
  ParameterDescription(
    /// The OID of the parameter's type.
    type_id: Int,
  )
}

/// What PostgreSQL said about one result column of a prepared statement.
///
/// `text` is the session's text type, the type of the column's name: a
/// `String` for every UTF-8 pool and connection, and a `BitArray` for a
/// server-encoded connection.
pub type ColumnDescription(text) {
  /// Describes the name and type of one result column.
  ColumnDescription(
    /// The column's name in the result, for example `id` or `?column?`.
    name: text,
    /// The OID of the column's type.
    type_id: Int,
    /// The type modifier, for example the length of a `varchar(20)` or the
    /// precision and scale of a `numeric(10,2)`, or -1 for none.
    type_modifier: Int,
    /// The OID of the table that the column comes from, or 0 for a column
    /// that no table column gives, such as `count(*)`.
    table_id: Int,
    /// The column number inside that table, or 0 when `table_id` is 0.
    column_number: Int,
  )
}

/// What PostgreSQL said about a prepared statement: the type of each
/// parameter and the description of each result column.
///
/// `text` is the session's text type, the type of the column names: a
/// `String` for every UTF-8 pool and connection, and a `BitArray` for a
/// server-encoded connection.
///
/// ### Refuse an answer with a password column <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/refuse_password_columns.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/interceptor.{
///   type Answer, type Outcome, type Request, CopyFromAnswer, CopyToAnswer,
///   SqlAnswer, StatementAnswer, refuse,
/// }
/// import dream_postgres/raw.{type ColumnDescription, type StatementDescription}
/// import gleam/list.{any}
/// import gleam/result.{try}
///
/// /// Refuses each answer that has a column named `password`, so no password
/// /// hash reaches the code that reads the rows.
/// pub fn refuse_password_columns(
///   request: Request,
///   next: fn(Request) -> Outcome,
/// ) -> Outcome {
///   next(request)
///   |> try(check_columns)
/// }
///
/// fn check_columns(answer: Answer) -> Outcome {
///   case answer {
///     StatementAnswer(description:, ..) | CopyToAnswer(description:, ..) ->
///       refuse_a_password_column(answer, description)
///     SqlAnswer(..) | CopyFromAnswer(..) -> Ok(answer)
///   }
/// }
///
/// fn refuse_a_password_column(
///   answer: Answer,
///   description: StatementDescription(String),
/// ) -> Outcome {
///   case any(description.columns, is_password) {
///     True -> Error(refuse("the answer has a password column"))
///     False -> Ok(answer)
///   }
/// }
///
/// fn is_password(column: ColumnDescription(String)) -> Bool {
///   column.name == "password"
/// }
/// ```
pub type StatementDescription(text) {
  /// Pairs the input types of a statement with its result columns.
  StatementDescription(
    /// One description for each parameter, in order.
    parameters: List(ParameterDescription),
    /// One description for each result column, in order.
    columns: List(ColumnDescription(text)),
  )
}

/// What a type OID is, from the server's catalog: its schema, its name and
/// its kind. A codec checks its column's or parameter's type with it.
///
/// `interceptor.rows` makes columns of base types only. An answer with a
/// column of an enum, a composite, a domain, a range or an array names
/// the type and its kind:
///
/// ### Answer with an enum column <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/answer_with_a_mood.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/interceptor.{type Outcome, type Request, StatementAnswer}
/// import dream_postgres/raw.{
///   Base, Binary, ColumnDescription, CommandResult, Enum, ParameterDescription,
///   StatementDescription, TypeDescription,
/// }
/// import gleam/option.{None, Some}
///
/// /// Answers `user.mood`, a query with one `text` parameter and a column of
/// /// the enum `mood`. `interceptor.rows` makes columns of base types only,
/// /// so this answer is built from its parts.
/// pub fn answer_with_a_mood(
///   request: Request,
///   next: fn(Request) -> Outcome,
/// ) -> Outcome {
///   case request.name {
///     Some("user.mood") ->
///       Ok(StatementAnswer(
///         description: StatementDescription(
///           parameters: [ParameterDescription(type_id: 25)],
///           columns: [
///             ColumnDescription(
///               name: "mood",
///               type_id: 16_400,
///               type_modifier: -1,
///               table_id: 0,
///               column_number: 0,
///             ),
///           ],
///         ),
///         types: [
///           TypeDescription(
///             id: 25,
///             schema: "pg_catalog",
///             name: "text",
///             kind: Base,
///           ),
///           TypeDescription(
///             id: 16_400,
///             schema: "public",
///             name: "mood",
///             kind: Enum(labels: ["happy", "sad"]),
///           ),
///         ],
///         result: CommandResult(
///           rows: [[Binary(<<"sad":utf8>>)]],
///           tag: "SELECT 1",
///           count: 1,
///         ),
///       ))
///     Some(_) | None -> next(request)
///   }
/// }
/// ```
pub type TypeDescription {
  /// Describes a PostgreSQL type and the types that make up its values.
  TypeDescription(
    /// The OID of the type.
    id: Int,
    /// The schema of the type, for example `pg_catalog` or `public`.
    schema: String,
    /// The name of the type, for example `int4` or `mood`.
    name: String,
    /// The kind of the type, with its parts.
    kind: TypeKind,
  )
}

/// The kind of a type, with the parts that the codecs need.
pub type TypeKind {
  /// A base type, such as `int4`, `text` or an extension's `vector`.
  Base
  /// An enum, with its labels in the order of the type.
  Enum(labels: List(String))
  /// A composite, with each field's name and type OID, in order.
  Composite(fields: List(#(String, Int)))
  /// A domain, with the OID of the type it is based on.
  Domain(base_type_id: Int)
  /// A range, with the OID of its element type.
  Range(element_type_id: Int)
  /// A multirange, with the OID of its range type.
  Multirange(range_type_id: Int)
  /// An array, with the OID of its element type.
  Array(element_type_id: Int)
  /// A pseudo-type, such as `void` or `record`.
  Pseudo
}

/// The result of one command: its rows, in cells, and its command tag.
pub type CommandResult {
  /// Holds the tag and rows returned by a completed SQL command.
  CommandResult(
    /// Each row, one cell per column, in column order.
    rows: List(List(Cell)),
    /// The tag that PostgreSQL sent, for example `INSERT 0 3` or `SELECT 2`.
    tag: String,
    /// The row count of the tag, or 0 for a tag with no count.
    count: Int,
  )
}
