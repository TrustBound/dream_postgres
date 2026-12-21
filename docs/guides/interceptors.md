# Interceptors

An interceptor is a function that each request of a connection goes through before it reaches the database. It can change the request, change or replace the answer, answer with no database, refuse the request, or only watch. This guide shows how to write one, the order of the chain, which requests go through it, and how to simulate a failure in a test. Each code block is a file that the tests of this package run.

## Table of Contents

- [Write an interceptor](#write-an-interceptor)
- [Add interceptors](#add-interceptors)
- [The order of the chain](#the-order-of-the-chain)
- [What goes through the chain](#what-goes-through-the-chain)
- [Answer with no database](#answer-with-no-database)
- [Build or change an answer](#build-or-change-an-answer)
- [Read a parameter](#read-a-parameter)
- [Read and answer a COPY](#read-and-answer-a-copy)
- [Simulate a failure](#simulate-a-failure)
- [Where to go next](#where-to-go-next)

## Write an interceptor

An interceptor has the type `fn(Request, fn(Request) -> Outcome) -> Outcome`. It gets the request and `next`, the rest of the chain. To pass the request on, it calls `next`. The `Outcome` is `Result(Answer, Reason)`: the answer of the database, or the reason of the failure.

A `Request` has four fields:

| Field | What it holds |
|---|---|
| `sql` | the SQL text |
| `name` | the name that `named` gave the query, or `None` |
| `parameters` | the parameters with their codecs, `$1` first, as `codec.field` makes them. A `run_sql` call has none. |
| `kind` | `Statement`, `Sql`, `CopyFrom(table, columns, rows)` or `CopyTo` |

These two interceptors change the request, and watch the time of each request:

### Two interceptors <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/request_tagging.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_postgres/interceptor.{type Outcome, type Request, Request}
import gleam/io.{println}
import gleam/option.{unwrap}
import gleam/order.{Eq, Gt, Lt}
import gleam/time/duration.{compare, milliseconds}
import gleam/time/timestamp.{difference, system_time}

/// Puts a comment in front of the SQL, so that `pg_stat_activity` and the
/// server log show which app sent it.
pub fn tag_with_app_name(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  next(Request(..request, sql: "/* billing */ " <> request.sql))
}

/// Prints the name of each request that took more than 500 milliseconds,
/// or its SQL when it has no name.
pub fn log_slow_queries(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  let started = system_time()
  let outcome = next(request)
  let elapsed = difference(started, system_time())
  case compare(elapsed, milliseconds(500)) {
    Gt -> println("slow query: " <> unwrap(request.name, request.sql))
    Lt | Eq -> Nil
  }
  outcome
}
```

The last `next` of the chain prepares the SQL of the request, checks the parameters and the row reader against the prepared statement, and runs it. So a changed request is still checked before it runs.

## Add interceptors

`intercept` adds an interceptor to the config, for each connection of the pool:

### Add two interceptors to the config <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/start_tagged_pool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_errors.{type Error}
import dream_postgres/config.{type Config, intercept}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection, start_pool}
import snippets/request_tagging.{log_slow_queries, tag_with_app_name}

pub fn start_tagged_pool(
  config: Config,
) -> Result(Connection, Error(PostgresError)) {
  config
  |> intercept(tag_with_app_name)
  |> intercept(log_slow_queries)
  |> start_pool
}
```

`add_connection_interceptor` adds an interceptor to one connection value, for the calls that use it. The connection that it got does not change.

### Add an interceptor to one call <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/tagged_query.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_errors.{type Error}
import dream_postgres/codec.{text}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection, add_connection_interceptor}
import dream_postgres/query.{one, query}
import dream_postgres/row.{single}
import snippets/request_tagging.{tag_with_app_name}

/// The SQL text that the server runs, with the tag in front of it.
pub fn current_sql(
  connection: Connection,
) -> Result(String, Error(PostgresError)) {
  query("SELECT current_query()")
  |> one(
    single(text),
    add_connection_interceptor(connection, using: tag_with_app_name),
  )
}
```

The test of `current_sql` gets `/* billing */ SELECT current_query()` back from the server.

## The order of the chain

1. The interceptors of the config, in the order that `intercept` added them. The first one gets the request first.
2. The interceptors of `add_connection_interceptor`, in the order that they were added.
3. The recorder of `config.record`, in record mode. It runs after all others, so it records the request as it reaches the database.
4. The database. On a connection of a recorder in playback mode, the recording answers in its place.

The interceptors of `recorder.intercept` are not in this chain. They change only the copy that the recorder keeps, so the database and the app get the real values. The [recorded queries guide](recorded-queries.md) shows them.

Inside a transaction and inside `run_with_connection`, each request goes through the same chain as on the pool.

## What goes through the chain

| Call | Kind of the request |
|---|---|
| `all`, `one`, `load_optional_row`, `affected` | `Statement` |
| `run_sql` | `Sql` |
| `BEGIN`, `COMMIT`, `ROLLBACK` and the savepoint commands of a transaction | `Sql` |
| `run_copy_from` | `CopyFrom`, with the table, the columns and the rows |
| `run_copy_to` | `CopyTo`, with the query inside the COPY as its SQL |

These go through no interceptor:

- `validate_queries`, because it runs no query. It only prepares each query.
- The `LISTEN` and `UNLISTEN` of a listener, which has a connection of its own.
- The statements that the driver sends for its own work: the load of the type catalog, and the `ROLLBACK` and the health check of a pool connection.

## Answer with no database

The outcome of the chain goes through the same row reader and the same error mapping as an answer of the database. So an interceptor can answer a request in a test, and the code under test reads that answer as a real one.

`rows` makes an answer of rows. `column` names each result column and its PostgreSQL base type, such as `int4` or `text`. Each field is checked against the type of its column, and written with its codec, as a parameter is. The command tag is `SELECT` and the number of rows.

### Answer a query with rows <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/answer_with_two_posts.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_postgres/codec.{field, int, text}
import dream_postgres/interceptor.{type Outcome, type Request, column, rows}
import gleam/option.{None, Some}

pub fn answer_with_two_posts(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  case request.name {
    Some("post.list") ->
      rows([column("id", "int4"), column("title", "text")], [
        [field(int, 1), field(text, "First")],
        [field(int, 2), field(text, "Second")],
      ])
    Some(_) | None -> next(request)
  }
}
```

The code under test reads this answer with its own row reader:

### The code under test <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/list_titles.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_errors.{type Error}
import dream_postgres/codec.{int, text}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection}
import dream_postgres/query.{all, named, query}
import dream_postgres/row.{type Row, column, row}

/// The id and the title of each post.
pub fn list_titles(
  connection: Connection,
) -> Result(List(#(Int, String)), Error(PostgresError)) {
  query("SELECT id, title FROM posts ORDER BY id")
  |> named("post.list")
  |> all(title_row(), connection)
}

fn title_row() -> Row(#(Int, String)) {
  use id <- column(int)
  use title <- column(text)
  row(#(id, title))
}
```

The test of `list_titles` on a connection with no database and `answer_with_two_posts` gives `[#(1, "First"), #(2, "Second")]`.

`command` makes the answer of a command with no rows. The row count is the last number of the tag, or 0 when the tag ends with no number:

### Answer a command with its tag <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/answer_three_updates.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_postgres/interceptor.{type Outcome, type Request, command}
import gleam/option.{None, Some}

pub fn answer_three_updates(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  case request.name {
    // `affected` reads this answer as 3.
    Some("user.deactivate_all") -> command("UPDATE 3")
    Some(_) | None -> next(request)
  }
}
```

An interceptor that answers a `run_sql` call with the answer of another kind of request makes the call fail with `InterceptorFailed`.

## Build or change an answer

An answer is made of the values of `dream_postgres/raw`: the cells of each row, the command tag, the description of the prepared statement and the types of its columns. An interceptor can build an answer from them, or change the answer of the database before the row reader reads it.

A `run_sql` call and the `BEGIN` and `COMMIT` of a transaction need a `SqlAnswer`, with one `CommandResult` for each statement. With this interceptor, a transaction commits on a connection with no database:

### Answer the commands of a transaction <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/answer_transaction_commands.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_postgres/interceptor.{type Outcome, type Request, Sql, SqlAnswer}
import dream_postgres/raw.{CommandResult}

/// Answers the `BEGIN` and the `COMMIT` of a transaction, so a test of the
/// transaction needs no database.
pub fn answer_transaction_commands(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  case request.kind, request.sql {
    Sql, "BEGIN" ->
      Ok(SqlAnswer([CommandResult(rows: [], tag: "BEGIN", count: 0)]))
    Sql, "COMMIT" ->
      Ok(SqlAnswer([CommandResult(rows: [], tag: "COMMIT", count: 0)]))
    _, _ -> next(request)
  }
}
```

`interceptor.rows` makes columns of base types only. An answer with a column of an enum, a composite, a domain, a range or an array names the type and its kind with a `TypeDescription`:

### Answer with an enum column <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/answer_with_a_mood.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_postgres/interceptor.{type Outcome, type Request, StatementAnswer}
import dream_postgres/raw.{
  Base, Binary, ColumnDescription, CommandResult, Enum, ParameterDescription,
  StatementDescription, TypeDescription,
}
import gleam/option.{None, Some}

/// Answers `user.mood`, a query with one `text` parameter and a column of
/// the enum `mood`. `interceptor.rows` makes columns of base types only,
/// so this answer is built from its parts.
pub fn answer_with_a_mood(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  case request.name {
    Some("user.mood") ->
      Ok(StatementAnswer(
        description: StatementDescription(
          parameters: [ParameterDescription(type_id: 25)],
          columns: [
            ColumnDescription(
              name: "mood",
              type_id: 16_400,
              type_modifier: -1,
              table_id: 0,
              column_number: 0,
            ),
          ],
        ),
        types: [
          TypeDescription(
            id: 25,
            schema: "pg_catalog",
            name: "text",
            kind: Base,
          ),
          TypeDescription(
            id: 16_400,
            schema: "public",
            name: "mood",
            kind: Enum(labels: ["happy", "sad"]),
          ),
        ],
        result: CommandResult(
          rows: [[Binary(<<"sad":utf8>>)]],
          tag: "SELECT 1",
          count: 1,
        ),
      ))
    Some(_) | None -> next(request)
  }
}
```

The row reader reads the cell with the codec of the enum, as it reads a row of the database. A query of `user.mood` read with `mood_codec` gives `Sad`.

An interceptor that calls `next` gets the answer of the database. It can change the rows, here to give NULL in place of the first column of each row:

### Hide the first column <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/hide_first_column.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_postgres/interceptor.{
  type Answer, type Outcome, type Request, CopyFromAnswer, CopyToAnswer,
  SqlAnswer, StatementAnswer,
}
import dream_postgres/raw.{type Cell, CommandResult, Null}
import gleam/list
import gleam/result

/// Gives NULL in place of the first column of each row that the database
/// sends.
pub fn hide_first_column(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  next(request)
  |> result.map(with_first_column_hidden)
}

fn with_first_column_hidden(answer: Answer) -> Answer {
  case answer {
    StatementAnswer(description:, types:, result: command_result) ->
      StatementAnswer(
        description:,
        types:,
        result: CommandResult(
          ..command_result,
          rows: list.map(command_result.rows, hide_first_cell),
        ),
      )
    SqlAnswer(..) | CopyFromAnswer(..) | CopyToAnswer(..) -> answer
  }
}

fn hide_first_cell(row: List(Cell)) -> List(Cell) {
  case row {
    [_first, ..rest] -> [Null, ..rest]
    [] -> []
  }
}
```

It can also read the description of the answer, and refuse it:

### Refuse an answer with a password column <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/refuse_password_columns.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_postgres/interceptor.{
  type Answer, type Outcome, type Request, CopyFromAnswer, CopyToAnswer,
  SqlAnswer, StatementAnswer, refuse,
}
import dream_postgres/raw.{type ColumnDescription, type StatementDescription}
import gleam/list.{any}
import gleam/result.{try}

/// Refuses each answer that has a column named `password`, so no password
/// hash reaches the code that reads the rows.
pub fn refuse_password_columns(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  next(request)
  |> try(check_columns)
}

fn check_columns(answer: Answer) -> Outcome {
  case answer {
    StatementAnswer(description:, ..) | CopyToAnswer(description:, ..) ->
      refuse_a_password_column(answer, description)
    SqlAnswer(..) | CopyFromAnswer(..) -> Ok(answer)
  }
}

fn refuse_a_password_column(
  answer: Answer,
  description: StatementDescription(String),
) -> Outcome {
  case any(description.columns, is_password) {
    True -> Error(refuse("the answer has a password column"))
    False -> Ok(answer)
  }
}

fn is_password(column: ColumnDescription(String)) -> Bool {
  column.name == "password"
}
```

## Read a parameter

An interceptor reads the value of a parameter with `deserialize_parameter` and a codec. The codec names the type again, because each parameter of a request has its own type. A codec of another type gives an error, never a value of the wrong type: `deserialize_parameter(id, text)` on an `int` parameter gives `DifferentType`. A parameter of `query.add_secret_parameter` is never read.

### Answer one user without the database <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/answer_user_seven.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_postgres/codec.{type Field, field, int, text}
import dream_postgres/interceptor.{
  type Outcome, type Request, DifferentType, NamedPartNotReadable,
  SecretParameter, UnreadableText, column, deserialize_parameter, rows,
}
import gleam/option.{Some}

/// Answers `user.find` for the user 7 without the database. Every other
/// request goes on to the database.
pub fn answer_user_seven(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  case request.name, request.parameters {
    Some("user.find"), [id] -> answer_user(id, request, next)
    _, _ -> next(request)
  }
}

fn answer_user(
  id: Field,
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  case deserialize_parameter(id, int) {
    Ok(7) -> rows([column("email", "text")], [[field(text, "ada@example.com")]])
    // Secret or unreadable parameters must go to the real database.
    Ok(_)
    | Error(SecretParameter(..))
    | Error(DifferentType(..))
    | Error(UnreadableText(..))
    | Error(NamedPartNotReadable(..)) -> next(request)
  }
}
```

A `custom` or `enum` codec reads a parameter of a `custom` or `enum` codec through its text form, the text that PostgreSQL reads.

A composite codec reads a parameter of its own type through the fields that its `write` function gives. Its reader reads them with `column` or `get_column_at`. A reader that uses `get_column_named` gives `NamedPartNotReadable`, because a parameter's fields have no names before the server describes the type.

## Read and answer a COPY

A `CopyFrom` request holds the table, the columns and the rows of a `run_copy_from`. `get_table_name` and `get_table_schema` read the table. `get_table_schema` gives `None` for a table found through the search path.

### Refuse a COPY into one table <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/refuse_audit_copies.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_postgres/interceptor.{
  type Outcome, type Request, type RequestKind, CopyFrom, CopyTo, Sql, Statement,
  refuse,
}
import dream_postgres/table.{get_table_name}

pub fn refuse_audit_copies(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  case copies_into_audit_log(request.kind) {
    True -> Error(refuse("audit_log takes no COPY"))
    False -> next(request)
  }
}

fn copies_into_audit_log(kind: RequestKind) -> Bool {
  case kind {
    CopyFrom(table:, ..) -> get_table_name(table) == "audit_log"
    Statement | Sql | CopyTo -> False
  }
}
```

`get_next_copy_row` gives the fields of the next row and the rows after it. Each read makes the rows again from the rows of the app. So an interceptor can read the rows, and the COPY still sends every row.

### Count the rows of a COPY <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/count_copied_rows.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_postgres/interceptor.{
  type Outcome, type Request, type RowFeed, CopyFrom, CopyFromAnswer, CopyTo,
  Sql, Statement, get_next_copy_row,
}
import gleam/option.{None, Some}

/// Stores nothing: answers each `copy_from` with the number of its rows.
pub fn count_copied_rows(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  case request.kind {
    CopyFrom(rows:, ..) -> Ok(CopyFromAnswer(count: count_rows(rows, 0)))
    Statement | Sql | CopyTo -> next(request)
  }
}

fn count_rows(rows: RowFeed, counted: Int) -> Int {
  case get_next_copy_row(rows) {
    Some(#(_fields, rest)) -> count_rows(rest, counted + 1)
    None -> counted
  }
}
```

`copy_to_rows` answers a `run_copy_to` with no database, as `rows` answers a query. The reader of the `run_copy_to` folds over these rows as it does over the rows of the database.

### Answer a COPY TO with rows <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/answer_user_export.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_postgres/codec.{field, int, nullable, text}
import dream_postgres/interceptor.{
  type Outcome, type Request, CopyFrom, CopyTo, Sql, Statement, column,
  copy_to_rows,
}
import gleam/option.{None, Some}

pub fn answer_user_export(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  case request.kind {
    CopyTo ->
      copy_to_rows([column("id", "int4"), column("email", "text")], [
        [field(int, 1), field(nullable(text), Some("ada@example.com"))],
        [field(int, 2), field(nullable(text), None)],
      ])
    Statement | Sql | CopyFrom(..) -> next(request)
  }
}
```

## Simulate a failure

Each builder gives a `Reason`. Return it as `Error(reason)`. The reason maps to the error kind of `dream_errors` as a real failure does.

| Builder | Failure | Kind |
|---|---|---|
| `create_server_error(sql_state, message)` | a server error with the SQLSTATE and the message | by the SQLSTATE: `DeadlockDetected` is `Retry`, `UniqueViolation` is `Conflict` |
| `connection_lost()` | the server closed the connection during the query | `Unavailable` |
| `timeout()` | the query did not finish before its deadline | `Timeout` |
| `refuse(reason)` | the interceptor refused the request, which never reaches the database | `Failed` |

### Simulate a deadlock <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/simulate_deadlock.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_postgres/interceptor.{
  type Outcome, type Request, create_server_error,
}
import dream_postgres/sql_state.{DeadlockDetected}
import gleam/option.{None, Some}

pub fn simulate_deadlock(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  case request.name {
    Some("account.transfer") ->
      Error(create_server_error(DeadlockDetected, "deadlock detected"))
    Some(_) | None -> next(request)
  }
}
```

In a transaction, a simulated failure rolls the transaction back, as a real one does.

### Simulate a lost connection <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/simulate_lost_connection.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_postgres/interceptor.{type Outcome, type Request, connection_lost}
import gleam/option.{None, Some}

pub fn simulate_lost_connection(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  case request.name {
    Some("report.build") -> Error(connection_lost())
    Some(_) | None -> next(request)
  }
}
```

### Simulate a timeout <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/simulate_timeout.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_postgres/interceptor.{type Outcome, type Request, timeout}
import gleam/option.{None, Some}

pub fn simulate_timeout(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  case request.name {
    Some("report.build") -> Error(timeout())
    Some(_) | None -> next(request)
  }
}
```

### Refuse a request <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/refuse_deletes.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_postgres/interceptor.{type Outcome, type Request, refuse}
import gleam/option.{None, Some}

pub fn refuse_deletes(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  case request.name {
    Some("user.delete") -> Error(refuse("the connection is read only"))
    Some(_) | None -> next(request)
  }
}
```

The tests run each of these on a connection with no database, and get the kinds `retry`, `unavailable`, `timeout` and `failed`.

## Where to go next

- [Recorded queries](recorded-queries.md): a recorder is an interceptor that records and plays back
- [Transactions](transactions.md): what a failure does in a transaction
- [Tracing](tracing.md): the spans of the requests
