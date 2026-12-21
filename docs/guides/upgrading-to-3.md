# Upgrading to 3.0

Dream Postgres 3.0 is a new client. Version 2.x wrapped `dream_postgres_client`, a fork of Pog. Version 3.0 has its own driver, and one module for each task: `dream_postgres/config`, `dream_postgres/pool`, `dream_postgres/query`, `dream_postgres/row`, `dream_postgres/transaction` and more. This guide puts each 2.x function next to its 3.0 form. The 2.x code blocks are the files at the release tag 2.0.0. The 3.0 code blocks are files that the tests of this package run against PostgreSQL.

## Table of Contents

- [What changed](#what-changed)
- [Each function and its new form](#each-function-and-its-new-form)
- [Start a pool](#start-a-pool)
- [Run a query](#run-a-query)
- [Turn a result into a response](#turn-a-result-into-a-response)
- [Run a pool under a supervisor](#run-a-pool-under-a-supervisor)
- [Recorded queries](#recorded-queries)
- [What 3.0 does not have](#what-30-does-not-have)
- [Update an earlier 3.0 checkout](#update-an-earlier-30-checkout)
- [Where to go next](#where-to-go-next)

## What changed

- The package no longer depends on `dream_postgres_client` or Pog. Remove `dream_postgres_client` from `gleam.toml`, and import the modules of `dream_postgres`, such as `dream_postgres/pool` and `dream_postgres/query`.
- A query reads its rows with a row reader and codecs, not with a `gleam/dynamic/decode` decoder. Before each run, the codecs are checked against the types of the parameters and the columns.
- Every failure is a `dream_errors.Error(PostgresError)`. Its kind, such as `NotFound` or `Conflict`, tells what to do. The cause holds every detail.
- The default TLS changed. 3.0 requires TLS, and checks the certificate of the server against the authorities of the operating system, and the host name. For a server with no TLS, such as a local test server, set `tls(TlsOff)`. The [connecting guide](connecting.md) shows each TLS setting.

## Each function and its new form

| 2.x | 3.0 |
|---|---|
| `client.new(pool_name)` | `default_config()`. A pool needs a name only under a supervisor: `create_pool_child(config, name:)`. |
| `client.host`, `port`, `database`, `user`, `password`, `pool_size` | use `set_pool_size` for the size and keep the other names in `dream_postgres/config` |
| `client.connect(config)` | `start_pool(config)` |
| `dream_postgres_client.supervised(config)` | `create_pool_child(config, name:)` |
| `dream_postgres_client.named_connection(name)` | `create_named_connection(name)` |
| `process.new_name("database")` for the pool name | `create_pool_name("database")` |
| `client.from_url(url)`, `client.parse_config(name, url)` | `parse_database_url(url)` in `dream_postgres/url`, which reads the URL as libpq does |
| `client.check(connection)` | none. To check the queries against the schema at boot, use `validate_queries`. |
| `dream_postgres_client.query(sql)` | `query(sql)` |
| `dream_postgres_client.parameter(dream_postgres_client.int(x))` | `parameter(codec.int, x)` |
| `dream_postgres_client.timeout(query, milliseconds)`, 5000 ms by default | `set_query_timeout(TimeoutAfter(milliseconds:))` on the config, for every query of the pool, or `set_query_timeout(NoTimeout)` for no client deadline. The default is still 5000 ms. |
| `dream_postgres_client.returning(decoder)` | a row reader: `column`, `get_column_at`, `get_column_named`, `row`, `single` |
| `dream_postgres_client.execute(connection)` and `query.first_row` | `one(reader, connection)`, or `load_optional_row` for zero or one row |
| `dream_postgres_client.execute(connection)` and `query.all_rows` | `all(reader, connection)` |
| `dream_postgres_client.execute(connection)` for a command | `affected(connection)`, which gives the row count |
| `query.NotFound`, `query.DatabaseError` | the kinds of `dream_errors.Error`, such as `NotFound`, `Conflict` and `Unavailable` |
| `dream_postgres_client.ConstraintViolated(constraint:, ..)` | the kind `Conflict`, and `error.get_constraint_name(error)` |
| `dream_postgres_client.transaction(connection, callback)` | `transaction(connection, database:, rollback_also_failed:)`, then `run_transaction(plan, callback)`, or a pipe of `step`, `check` and `commit`. The error is a `dream_errors.Error(cause)`, and a failed rollback keeps both errors. See the [transactions guide](transactions.md). |
| `recorder.new()`, `directory`, `name` | `recorder.recorder(file: path)`, with the whole path |
| `recorder.mode`, `recorder.start` | `mode` and `start_recorder` in `dream_postgres/recorder` |
| `recorder.connect(recorder, config)` | `config \|> record(recorder) \|> start` |
| `recorder.stop(recorder)`, which gave `Result(Nil, String)` | `stop_pool(connection)`, which also stops the recorder |
| `recorder.Record`, `recorder.Playback`, `recorder.Passthrough` | the same, and `recorder.RecordMissing` |
| `recorder.parse_mode` | none: the test reads the mode from its own config |
| `recorder.key` | `recorder.match_on`, with `match.create_sql_and_parameters_key`, `match.create_sql_key` or a function of the app |
| `query_transformer`, `result_transformer` | `recorder.intercept`, such as `normalize.create_uuid_normalizer` and `normalize.create_timestamp_normalizer` |
| `recorder.error`, `recorder.describe_error` | the reasons `RequestNotRecorded`, `RequestNotMatched` and `RecorderStopped` of `dream_postgres/error`, and `error.format_error` |

## Start a pool

### Start a pool in 2.x <a href="https://github.com/TrustBound/dream_postgres/blob/2.0.0/test/snippets/readme_connection_setup.gleam#L9-L23"><img align="right" alt="Code at 2.0.0" src="https://img.shields.io/badge/%F0%9F%93%9C_code_at-2.0.0-lightgrey.svg?style=flat-square"></a>

```gleam
pub fn database_config() -> postgres.Config {
  let pool_name = process.new_name("db_pool")
  postgres.new(pool_name)
  |> postgres.host("localhost")
  |> postgres.port(5432)
  |> postgres.database("myapp")
  |> postgres.user("postgres")
  |> postgres.password("secret")
  |> postgres.pool_size(15)
}

pub fn connect_database() -> Result(postgres.Connection, actor.StartError) {
  database_config()
  |> postgres.connect()
}
```

### Start a pool in 3.0 <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/upgrade_connect_database.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_errors.{type Error}
import dream_postgres/config.{
  database, default_config, host, password, port, set_pool_size, user,
}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection, start_pool}

/// The pool of the 2.x README, in the 3.0 form. It has no pool name: a
/// name is only for a pool under a supervisor.
pub fn connect_database() -> Result(Connection, Error(PostgresError)) {
  default_config()
  |> host("localhost")
  |> port(5432)
  |> database("myapp")
  |> user("postgres")
  |> password("secret")
  |> set_pool_size(15)
  |> start_pool
}
```

`start_pool` gives `Result(Connection, Error(PostgresError))`. A config that is not valid is an error of `start_pool`, with the reason `InvalidConfig`. The connections connect in the background, so a server that does not answer shows as an error of the first query.

## Run a query

In 2.x, a query decoded its rows with a decoder, and `execute` gave all rows:

### Find a user in 2.x <a href="https://github.com/TrustBound/dream_postgres/blob/2.0.0/test/snippets/guide_queries_sql.gleam#L10-L32"><img align="right" alt="Code at 2.0.0" src="https://img.shields.io/badge/%F0%9F%93%9C_code_at-2.0.0-lightgrey.svg?style=flat-square"></a>

```gleam
pub type FindUserRow {
  FindUserRow(id: Int, name: String, email: String)
}

pub fn find_user(
  db: dream_postgres_client.Connection,
  id: Int,
) -> Result(
  dream_postgres_client.Returned(FindUserRow),
  dream_postgres_client.QueryError,
) {
  let decoder = {
    use id <- decode.field(0, decode.int)
    use name <- decode.field(1, decode.string)
    use email <- decode.field(2, decode.string)
    decode.success(FindUserRow(id:, name:, email:))
  }
  "SELECT id, name, email FROM users WHERE id = $1"
  |> dream_postgres_client.query
  |> dream_postgres_client.parameter(dream_postgres_client.int(id))
  |> dream_postgres_client.returning(decoder)
  |> dream_postgres_client.execute(db)
}
```

In 3.0, a row reader reads each column with a codec, and `one` gives the one row:

### Find a user in 3.0 <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/upgrade_find_user.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_errors.{type Error}
import dream_postgres/codec.{int, text}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection}
import dream_postgres/query.{named, one, parameter, query}
import dream_postgres/row.{type Row, column, row}

pub type FindUserRow {
  FindUserRow(id: Int, name: String, email: String)
}

pub fn find_user(
  id: Int,
  connection: Connection,
) -> Result(FindUserRow, Error(PostgresError)) {
  "SELECT id, name, email FROM users WHERE id = $1"
  |> query
  |> named("user.find")
  |> parameter(int, id)
  |> one(find_user_row(), connection)
}

fn find_user_row() -> Row(FindUserRow) {
  use id <- column(int)
  use name <- column(text)
  use email <- column(text)
  row(FindUserRow(id:, name:, email:))
}
```

`named` gives the query a name. The errors, the boot check and the spans show that name.

## Turn a result into a response

In 2.x, `query.first_row` turned the result into `NotFound` or `DatabaseError`:

### Answer with one user in 2.x <a href="https://github.com/TrustBound/dream_postgres/blob/2.0.0/test/snippets/guide_queries_show_user.gleam#L19-L34"><img align="right" alt="Code at 2.0.0" src="https://img.shields.io/badge/%F0%9F%93%9C_code_at-2.0.0-lightgrey.svg?style=flat-square"></a>

```gleam
pub fn user_response(
  result: Result(
    dream_postgres_client.Returned(sql.FindUserRow),
    dream_postgres_client.QueryError,
  ),
) -> Response {
  case query.first_row(result) {
    Ok(user) ->
      Response(
        200,
        int.to_string(user.id) <> ": " <> user.name <> " <" <> user.email <> ">",
      )
    Error(query.NotFound) -> Response(404, "No user with that id")
    Error(query.DatabaseError) -> Response(500, "Internal server error")
  }
}
```

In 3.0, `one` gives `NotFound` itself, with the reason `NoRows` in its `PostgresError` cause. Match on the kind of the error:

### Answer with one user in 3.0 <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/upgrade_show_user.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_errors.{type Error, NotFound}
import dream_postgres/error.{type PostgresError}
import snippets/upgrade_find_user.{type FindUserRow}

pub type Response {
  Response(status: Int, body: String)
}

pub fn show_user_response(
  result: Result(FindUserRow, Error(PostgresError)),
) -> Response {
  case result {
    Ok(user) -> Response(200, user.name)
    Error(NotFound(..)) -> Response(404, "User not found")
    Error(_other) -> Response(500, "Internal server error")
  }
}
```

In 2.x, a duplicate was a `ConstraintViolated` error with the constraint name:

### Answer 409 for a duplicate email in 2.x <a href="https://github.com/TrustBound/dream_postgres/blob/2.0.0/test/snippets/guide_queries_create_user.gleam#L21-L34"><img align="right" alt="Code at 2.0.0" src="https://img.shields.io/badge/%F0%9F%93%9C_code_at-2.0.0-lightgrey.svg?style=flat-square"></a>

```gleam
pub fn created_response(
  result: Result(
    dream_postgres_client.Returned(sql.CreateUserRow),
    dream_postgres_client.QueryError,
  ),
) -> Response {
  case result {
    Error(dream_postgres_client.ConstraintViolated(
      constraint: "users_email_key",
      ..,
    )) -> Response(409, "That email is already taken")
    _ -> new_user_response(result)
  }
}
```

In 3.0, a unique violation has the kind `Conflict`. `error.constraint_name` gives the constraint name when two unique constraints need two answers.

### Answer 409 for a duplicate email in 3.0 <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/upgrade_create_user.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_errors.{type Error, Conflict}
import dream_postgres/codec.{int, text}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection}
import dream_postgres/query.{named, one, parameter, query}
import dream_postgres/row.{single}
import gleam/int.{to_string}
import snippets/upgrade_show_user.{type Response, Response}

pub fn create_user(
  name: String,
  email: String,
  connection: Connection,
) -> Result(Int, Error(PostgresError)) {
  "INSERT INTO users (name, email) VALUES ($1, $2) RETURNING id"
  |> query
  |> named("user.create")
  |> parameter(text, name)
  |> parameter(text, email)
  |> one(single(int), connection)
}

pub fn created_response(result: Result(Int, Error(PostgresError))) -> Response {
  case result {
    Ok(id) -> Response(201, "Created user " <> to_string(id))
    Error(Conflict(..)) -> Response(409, "That email is already taken")
    Error(_other) -> Response(500, "Internal server error")
  }
}
```

## Run a pool under a supervisor

### A supervised pool in 2.x <a href="https://github.com/TrustBound/dream_postgres/blob/2.0.0/test/snippets/guide_connecting_supervised.gleam#L13-L30"><img align="right" alt="Code at 2.0.0" src="https://img.shields.io/badge/%F0%9F%93%9C_code_at-2.0.0-lightgrey.svg?style=flat-square"></a>

```gleam
pub fn start_supervised(
  database_url: String,
) -> Result(postgres.Connection, String) {
  let pool_name = process.new_name("app_database")
  use config <- result.try(
    postgres.parse_config(pool_name, database_url)
    |> result.map_error(explain),
  )
  use _supervisor <- result.try(
    supervisor.new(supervisor.OneForOne)
    |> supervisor.add(
      dream_postgres_client.supervised(postgres.pool_size(config, 15)),
    )
    |> supervisor.start()
    |> result.replace_error("The supervisor did not start"),
  )
  Ok(dream_postgres_client.named_connection(pool_name))
}
```

### A supervised pool in 3.0 <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/supervised_pool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_errors.{type Error}
import dream_postgres/codec.{text}
import dream_postgres/config.{type Config}
import dream_postgres/error.{type PostgresError, format_error}
import dream_postgres/pool.{
  type PoolName, create_named_connection, create_pool_child,
}
import dream_postgres/query.{one, query}
import dream_postgres/row.{single}
import gleam/otp/actor.{type Started}
import gleam/otp/static_supervisor.{type Supervisor, OneForOne, add, new, start}
import gleam/result.{map_error, replace_error, try}

/// Starts the app's supervisor with the pool under it. The pool runs
/// under `pool_name`, also after a restart.
pub fn start_supervisor(
  config: Config,
  pool_name: PoolName,
) -> Result(Started(Supervisor), String) {
  use pool_child <- try(
    create_pool_child(config, name: pool_name)
    |> map_error(format_error),
  )
  new(OneForOne)
  |> add(pool_child)
  |> start
  |> replace_error("the supervisor did not start")
}

/// Any process can reach the pool by its name.
pub fn current_database(
  pool_name: PoolName,
) -> Result(String, Error(PostgresError)) {
  "SELECT current_database()"
  |> query
  |> one(single(text), create_named_connection(pool_name))
}
```

After the supervisor starts, `create_named_connection(pool_name)` gives the connection of the pool, as `current_database` shows. It stays valid when the supervisor starts the pool again.

## Recorded queries

### Start a recorder and connect in 2.x <a href="https://github.com/TrustBound/dream_postgres/blob/2.0.0/test/snippets/guide_recording_setup.gleam#L13-L36"><img align="right" alt="Code at 2.0.0" src="https://img.shields.io/badge/%F0%9F%93%9C_code_at-2.0.0-lightgrey.svg?style=flat-square"></a>

```gleam
pub fn start_recorder(
  mode: recorder.Mode,
  directory: String,
  test_name: String,
) -> Result(recorder.Recorder, String) {
  recorder.new()
  |> recorder.directory(directory)
  |> recorder.name(test_name)
  |> recorder.mode(mode)
  |> recorder.start()
}

/// In playback mode, nothing connects to `database_url`.
pub fn connect(
  recording: recorder.Recorder,
  database_url: String,
) -> Result(dream_postgres_client.Connection, String) {
  use config <- result.try(
    postgres.parse_config(process.new_name("test_database"), database_url)
    |> result.map_error(string.inspect),
  )
  recorder.connect(recording, config)
  |> result.map_error(string.inspect)
}
```

### Start a recorder in 3.0 <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/start_api_key_recorder.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_errors.{type Error}
import dream_postgres/error.{type PostgresError}
import dream_postgres/normalize.{
  apply_normalizer, create_timestamp_normalizer, create_uuid_normalizer,
}
import dream_postgres/recorder.{
  type Mode, type Recorder, create_sql_and_parameters_key, intercept, match_on,
  mode, recorder, start_recorder,
}

/// Starts the recorder of the test that creates an API key. The test
/// gives the mode, which it reads from its own config.
pub fn start_api_key_recorder(
  recorder_mode: Mode,
) -> Result(Recorder, Error(PostgresError)) {
  let ids = create_uuid_normalizer(keep: [])
  let times = create_timestamp_normalizer(window_days: 400)
  recorder(file: "test/recordings/api_key_create.json")
  |> mode(recorder_mode)
  |> match_on(create_sql_and_parameters_key)
  |> intercept(fn(request, next) { apply_normalizer(request, ids, next) })
  |> intercept(fn(request, next) { apply_normalizer(request, times, next) })
  |> start_recorder
}
```

`config.record` attaches the recorder to the 3.0 `Config`, and `pool.start_pool` makes the connection. In playback mode it connects to nothing. The recording file of 2.x has another format, so record each test again in 3.0. Playback is now in order. In 2.x, a query got the first recording with the same SQL and parameters that it had not given yet, so different queries could come in any order. In 3.0, each request must be the next request of the recording, or it fails with the reason `RequestNotMatched`. So tests that share a recording run one at a time, in the order of the record run. [How a request finds its answer](recorded-queries.md#how-a-request-finds-its-answer) gives the details. The [recorded queries guide](recorded-queries.md) shows the new file.

## What 3.0 does not have

These 2.x functions have no 3.0 form:

- `client.check`: 3.0 has no call that only checks that the database answers. `validate_queries` checks the queries against the schema at boot.
- `recorder.parse_mode`: the test reads the mode from its own config, and gives the `recorder.Mode` value to `recorder.mode`.

## Update an earlier 3.0 checkout

If you have used the unreleased driver on the 3.0 branch, update your imports and any function captures. Code coming directly from 2.x can use the preceding examples. The following table compares the exported interfaces of the two 3.0 checkouts. Each row belongs to a module under `dream_postgres/`.

- Dream Model generators should pass the connection last to `load_schema_fingerprint`, `validate_schema` and `validate_queries`. Regenerate clients that use earlier row readers or configuration helpers.
- In Dream Migrate, check transaction steps and uses of `run_with_connection`. The callback to `add_dependent_step` receives the previous value first and the connection last. Explicitly labelled COPY options still follow the connection.
- Use `create_uuid_normalizer` once per recording and `create_timestamp_normalizer` for its time window. Pass the policy to `apply_normalizer(request, policy, next)` in your interceptor. See [Recorded queries](recorded-queries.md).
- Resolve Dream Errors 2 from Hex. Pattern match on the shared error kind and read the `PostgresError` cause for the query, SQLSTATE and server fields. Do not log query parameters or credentials.

| Module | Earlier 3.0 checkout | Updated 3.0 checkout |
|---|---|---|
| `boot_check` | `check_schema(Connection, List(SchemaFingerprint)) -> Result(Nil, List(Error(PostgresError)))` | `validate_schema(List(SchemaFingerprint), Connection) -> Result(Nil, List(Error(PostgresError)))` |
| `boot_check` | `schema_fingerprint(Connection, List(String), List(String)) -> Result(String, Error(PostgresError))` | `load_schema_fingerprint(List(String), List(String), Connection) -> Result(String, Error(PostgresError))` |
| `boot_check` | `verify_queries(Connection, List(List(QueryCheck))) -> Result(Nil, List(Error(PostgresError)))` | `validate_queries(List(List(QueryCheck)), Connection) -> Result(Nil, List(Error(PostgresError)))` |
| `config` | `cancel_timeout(Config, Int) -> Config` | `set_cancel_timeout(Config, Int) -> Config` |
| `config` | `checkout_timeout(Config, Int) -> Config` | `set_checkout_timeout(Config, Int) -> Config` |
| `config` | `connect_timeout(Config, Int) -> Config` | `set_connect_timeout(Config, Int) -> Config` |
| `config` | `health_check_interval(Config, Int) -> Config` | `set_health_check_interval(Config, Int) -> Config` |
| `config` | `pool_events(Config, Subject(PoolEvent)) -> Config` | `set_pool_events(Config, Subject(PoolEvent)) -> Config` |
| `config` | `pool_size(Config, Int) -> Config` | `set_pool_size(Config, Int) -> Config` |
| `config` | `query_timeout(Config, QueryTimeout) -> Config` | `set_query_timeout(Config, QueryTimeout) -> Config` |
| `config` | `reconnect_delays(Config, first_delay_milliseconds: Int, longest_delay_milliseconds: Int) -> Config` | `set_reconnect_delays(Config, first_delay_milliseconds: Int, longest_delay_milliseconds: Int) -> Config` |
| `config` | `reconnect_strategy(Config, fn(ReconnectStep) -> Int) -> Config` | `set_reconnect_strategy(Config, fn(ReconnectStep) -> Int) -> Config` |
| `config` | `return_rollback_timeout(Config, Int) -> Config` | `set_return_rollback_timeout(Config, Int) -> Config` |
| `config` | `secret_column(Config, String, Codec(a), with: a) -> Config` | `add_secret_column(Config, String, Codec(a), with: a) -> Config` |
| `config` | `secret_text(Config, String, with: String) -> Config` | `add_secret_text(Config, String, with: String) -> Config` |
| `config` | `setup_timeout(Config, Int) -> Config` | `set_setup_timeout(Config, Int) -> Config` |
| `config` | `statement_cache(Config, StatementCache) -> Config` | `set_statement_cache(Config, StatementCache) -> Config` |
| `copy` | `copy_from(Connection, into: Table, columns: List(String), rows: List(a), write: fn(a) -> List(Field)) -> Result(Int, Error(PostgresError))` | `run_copy_from(Connection, into: Table, columns: List(String), rows: List(a), write: fn(a) -> List(Field)) -> Result(Int, Error(PostgresError))` |
| `copy` | `copy_to(Connection, Query, read: Row(a), from: b, with: fn(b, a) -> b) -> Result(b, Error(PostgresError))` | `run_copy_to(Query, Connection, read: Row(a), from: b, with: fn(b, a) -> b) -> Result(b, Error(PostgresError))` |
| `error` | `describe_error(Error(PostgresError)) -> String` | `format_error(Error(PostgresError)) -> String` |
| `interceptor` | `next_copy_row(RowFeed) -> Option(#(List(Field), RowFeed))` | `get_next_copy_row(RowFeed) -> Option(#(List(Field), RowFeed))` |
| `interceptor` | `read_parameter(Field, Codec(a)) -> Result(a, ParameterReadError)` | `deserialize_parameter(Field, Codec(a)) -> Result(a, ParameterReadError)` |
| `interceptor` | `server_error(SqlState, String) -> Reason` | `create_server_error(SqlState, String) -> Reason` |
| `json` | `decode_json(Json, Decoder(a)) -> Result(a, DecodeError)` | `deserialize_json(Json, Decoder(a)) -> Result(a, DecodeError)` |
| `listener` | `monitor_listener(Listener) -> Result(Monitor, Error(PostgresError))` | `start_listener_monitor(Listener) -> Result(Monitor, Error(PostgresError))` |
| `listener` | `supervised_listener(Config, name: ListenerName) -> Result(ChildSpecification(Listener), Error(PostgresError))` | `create_listener_child(Config, name: ListenerName) -> Result(ChildSpecification(Listener), Error(PostgresError))` |
| `normalize` | `generated_uuids(keep: List(String)) -> fn(Request, fn(Request) -> Result(Answer, Reason)) -> Result(Answer, Reason)` | `create_uuid_normalizer(keep: List(String)) -> Normalizer` |
| `normalize` | `timestamps_near_now(window_days: Int) -> fn(Request, fn(Request) -> Result(Answer, Reason)) -> Result(Answer, Reason)` | `create_timestamp_normalizer(window_days: Int) -> Normalizer` |
| `pool` | `named_connection(PoolName) -> Connection` | `create_named_connection(PoolName) -> Connection` |
| `pool` | `supervised_pool(Config, name: PoolName) -> Result(ChildSpecification(Connection), Error(PostgresError))` | `create_pool_child(Config, name: PoolName) -> Result(ChildSpecification(Connection), Error(PostgresError))` |
| `pool` | `with_connection(Connection, fn(Connection) -> a) -> Result(a, Error(PostgresError))` | `run_with_connection(Connection, run: fn(Connection) -> a) -> Result(a, Error(PostgresError))` |
| `pool` | `with_interceptor(Connection, fn(Request, fn(Request) -> Result(Answer, Reason)) -> Result(Answer, Reason)) -> Connection` | `add_connection_interceptor(Connection, using: fn(Request, fn(Request) -> Result(Answer, Reason)) -> Result(Answer, Reason)) -> Connection` |
| `posix` | `posix_codes() -> List(Posix)` | `get_codes() -> List(Posix)` |
| `posix` | `posix_name(Posix) -> String` | `get_name(Posix) -> String` |
| `query` | `maybe_one(Query, Row(a), Connection) -> Result(Option(a), Error(PostgresError))` | `load_optional_row(Query, Row(a), Connection) -> Result(Option(a), Error(PostgresError))` |
| `query` | `secret_parameter(Query, Codec(a), a) -> Query` | `add_secret_parameter(Query, Codec(a), a) -> Query` |
| `reconnect` | `full_jitter(ReconnectStep) -> Int` | `get_jitter_delay(ReconnectStep) -> Int` |
| `recorder` | `sql_and_parameters(Request) -> String` | `create_sql_and_parameters_key(Request) -> String` |
| `recorder` | `sql_only(Request) -> String` | `create_sql_key(Request) -> String` |
| `recording` | `recorded_failure(Reason) -> Option(RecordedFailure)` | `get_recorded_failure(Reason) -> Option(RecordedFailure)` |
| `row` | `column_at(Int, Codec(a), fn(a) -> Row(b)) -> Row(b)` | `get_column_at(Int, Codec(a), fn(a) -> Row(b)) -> Row(b)` |
| `row` | `column_named(String, Codec(a), fn(a) -> Row(b)) -> Row(b)` | `get_column_named(String, Codec(a), fn(a) -> Row(b)) -> Row(b)` |
| `table` | `table_in_schema(String, String) -> Table` | `create_table_in_schema(String, String) -> Table` |
| `transaction` | `keep_both_errors(Error(PostgresError), PostgresError) -> PostgresError` | `create_rollback_failure(Error(PostgresError), PostgresError) -> PostgresError` |
| `transaction` | `read_only(Transaction(a, b, c)) -> Transaction(a, b, c)` | `set_read_only(Transaction(a, b, c)) -> Transaction(a, b, c)` |
| `transaction` | `step_with(Transaction(a, b, HasSteps), fn(Connection, a) -> Result(c, Error(PostgresError))) -> Transaction(c, b, HasSteps)` | `add_dependent_step(Transaction(a, b, HasSteps), fn(a, Connection) -> Result(c, Error(PostgresError))) -> Transaction(c, b, HasSteps)` |

## Where to go next

- [Getting started](getting-started.md): a first program with 3.0
- [Queries](queries.md): readers, codecs and the error of each failure
- [Recorded queries](recorded-queries.md): the recorder of 3.0
