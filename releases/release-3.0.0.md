# dream_postgres 3.0.0 Release Notes

**Release Date:** Unreleased

Dream Postgres 3.0.0 is a new client with its own driver. Version 2.x wrapped `dream_postgres_client`, a fork of Pog. Version 3.0.0 speaks the PostgreSQL wire protocol itself, and has one module for each task: `dream_postgres/config`, `dream_postgres/pool`, `dream_postgres/query`, `dream_postgres/row`, `dream_postgres/transaction` and more.

It is a major version because almost every public function changed. Every failure is now a `dream_errors.Error(PostgresError)`, a query reads its rows with codecs in place of a decoder, and TLS is on by default. Read the [upgrade guide](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/upgrading-to-3.md) before you upgrade.

## Key Highlights

- **Its own driver (breaking)**: the package no longer depends on `dream_postgres_client` or Pog. It logs in, runs queries, prepares statements and cancels them over its own connections
- **Queries checked before they run**: each parameter and column is checked against the types of the server before a query runs, and `validate_queries` checks every query against the database when the app starts
- **Errors from Dream Errors 2.0.0 (breaking)**: every failure is a `dream_errors.Error(PostgresError)`. The kind, such as `NotFound`, `Conflict` or `Retry`, tells what to do, and the cause holds every field that PostgreSQL sent
- **TLS by default (breaking)**: a pool requires TLS and checks the certificate and the host name. For a local server with no TLS, set `tls(TlsOff)`
- **Transactions as a pipe**: steps, checks, savepoints and isolation levels, and a failed rollback keeps both errors
- **Codecs for the types of PostgreSQL**: JSON, arrays, ranges, dates and times, network addresses, geometry, text search, money, ltree, hstore, citext and pgvector, and your own enums and composite types
- **More of PostgreSQL**: binary `COPY`, `LISTEN` and `NOTIFY`, an OpenTelemetry span for each statement, and interceptors that change, log, answer or refuse a query
- **A supervised pool**: alone or under your supervisor, with reconnects, a backoff with jitter, health checks and pool events

## What's New

### A driver of its own

The driver logs in with SCRAM-SHA-256 (with channel binding), MD5 or a cleartext password, over TCP or TLS, with protocol 3.0 or 3.2. Each connection keeps a cache of named prepared statements, 512 by default. A query that runs past its deadline is cancelled, and its connection stays usable. `set_query_timeout(NoTimeout)` turns the client deadline off.

### Pools and supervision

`start_pool` starts a pool, and `create_pool_child(config, name:)` gives a child for your supervisor. `create_pool_name` makes the name, and `create_named_connection` gives a connection from it. A supervised pool stays up while its server is down, and reconnects with the wait that a backoff strategy sets. Pool events tell your app of each member, each hold and the stop.

### Queries and rows

`query(sql)` builds a query, and `parameter(query, codec, value)` adds a typed parameter. `add_secret_parameter` adds a value that no recording, error or span shows. A row reader reads the columns: `column`, `get_column_at`, `get_column_named`, `row` and `single`. `one`, `load_optional_row`, `all` and `affected` run the query. `named` gives a query a name that errors and spans show.

### Errors

Every failure is a `dream_errors.Error(PostgresError)`. The `PostgresError` holds the reason, the query name and the SQL text. A server error keeps every field of the report, and readers give them: `get_server_error`, `get_sql_state`, `get_constraint_name`, `get_table_name` and `get_column_name`. `dream_postgres/sql_state` names every SQLSTATE of PostgreSQL, with its condition name and class. `one` gives `NotFound` with the reason `NoRows` when the query finds no row.

### Transactions

`transaction(connection, database:, rollback_also_failed:)` makes a plan, and `run_transaction` runs it with a callback. A pipe of `step`, `check` and `commit` does the same without a callback. A deadlock or a serialization failure is a `Retry` error. See the [transactions guide](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/transactions.md).

### Codecs

`dream_postgres/codec` has a codec for each built-in type, and `standard_codecs` lists them. Enums, composite types and custom codecs map the types of your schema. `dream_postgres/vector` adds the vector, half vector and sparse vector of pgvector. Each value type has a text form, as PostgreSQL writes it. See the [codecs guide](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/codecs.md).

### Recorded queries

`recorder.recorder(file: path)` starts in `Playback` mode. Use `recorder.mode(recorder.RecordMissing)` in the pipeline to record queries against PostgreSQL when the file is absent and play them back when it exists. `recorder.match_on` sets how a request finds its recording, and `recorder.intercept` normalizes values such as generated UUIDs and timestamps. See the [recorded queries guide](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/recorded-queries.md).

### COPY, LISTEN and NOTIFY, and tracing

`dream_postgres/copy` loads rows into a table and reads them out with binary `COPY`. `dream_postgres/listener` gets the notifications of a channel, keeps its subscriptions across a lost connection, and tells subscribers of the loss. Each statement makes an OpenTelemetry span, with the warning code of the statement when the server sends one.

### Interceptors

An interceptor sees each request before it runs. It can change it, log it, answer it or refuse it, in tests or in production. `deserialize_parameter` reads a parameter of the request, and an interceptor can read the table and the rows of a `COPY`.

### A reader for each property

A function that reads a property of one value starts with `get_`, such as `query.get_statement_sql` and `table.get_table_schema`. The doc of each reader has a tested example.

## Removed

- `dream_postgres_client` and Pog: import the modules of `dream_postgres` in their place
- `client.check`: 3.0.0 has no call that only checks that the database answers. `validate_queries` checks the queries against the schema at boot
- `recorder.parse_mode`: the test reads the mode from its own config, and gives the `recorder.Mode` value to `recorder.mode`
- `gleam/dynamic/decode` decoders for rows: a row reader with codecs reads the columns
- The upgrade guide puts each 2.x function next to its 3.0.0 form

## Bug Fixes

Standalone server-text connections and listeners now validate session timeouts before starting. Zero or negative setup time returns an error with the cause `InvalidConfig(InvalidSetupTimeout(milliseconds))`. Pool checkout and health check settings have no effect on these connections.

The URL reader keeps the 2.0.0 behavior. The user and password come from the URL. The query string sets parameters and leaves the database name alone.

## Known Limits

- No Unix socket connection. A URL with no host, or with a host that is a path, is an `Invalid` error with the fault `UnixSocketNotSupported` or `UnixSocketHost`
- One host for each pool. A URL with more than one host is an `Invalid` error with the fault `MultipleHosts`
- The Erlang target only

## Testing

- On a Mac13,1 with Gleam 1.19.2, all 5,660 tests passed in 2 minutes 38 seconds across PostgreSQL 16 through 19. They covered all 8,076 executable lines in 165 source files.
- The suite requires 100% line coverage of every source module, including the driver. It checks both directions of binary COPY with one million rows and tests cancellation while the application holds a result.
- PostgreSQL 16, 17, 18 and 19 run on disposable databases. The connection tests cover plain TCP and TLS with a local test authority.
- The documentation check compares examples with the files in `test/snippets/` and verifies file and command references. The upgrade guide also checks examples against the 2.0.0 tag.

## Upgrading

For a project that already uses the unpublished driver, follow the [3.0 checkout migration table](../docs/guides/upgrading-to-3.md#update-an-earlier-30-checkout) for all 46 changed calls. Use the published Dream Errors 2 package from Hex.

Update your dependencies:

```toml
[dependencies]
dream_postgres = ">= 3.0.0 and < 4.0.0"
```

Then run:

```bash
gleam deps update dream_postgres
```

### Migration Guide

The [upgrade guide](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/upgrading-to-3.md) has each step, with the 2.x code next to the 3.0.0 code:

1. Remove `dream_postgres_client` from `gleam.toml`, and import the modules of `dream_postgres`.
2. Start a pool with `default_config()` and `start_pool`, or `create_pool_child(config, name:)` under a supervisor. For a local server with no TLS, add `tls(TlsOff)`.
3. Read a URL with `parse_database_url(url)` in `dream_postgres/url`.
4. Give each parameter its codec, and read each row with a row reader in place of a decoder.
5. Match on the kind of the `dream_errors.Error`, such as `NotFound` or `Conflict`, and read the details with the readers of `dream_postgres/error`.
6. Move a transaction to `transaction` and `run_transaction`, or a pipe of `step`, `check` and `commit`.
7. Move a recorder to `recorder.recorder(file: path)` and `start_recorder`.

## Documentation

- [dream_postgres](https://hexdocs.pm/dream_postgres) - v3.0.0
- [README](https://github.com/TrustBound/dream_postgres/blob/3.0.0/README.md)
- [Getting started](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/getting-started.md)
- [Connecting to PostgreSQL](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/connecting.md)
- [Queries](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/queries.md)
- [Transactions](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/transactions.md)
- [Upgrading to 3.0.0](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/upgrading-to-3.md)
- [Changelog](https://github.com/TrustBound/dream_postgres/blob/3.0.0/CHANGELOG.md)

## Community

- [Discussions](https://github.com/TrustBound/dream/discussions)
- [Report Issues](https://github.com/TrustBound/dream_postgres/issues)
- [Contributing Guide](https://github.com/TrustBound/dream_postgres/blob/3.0.0/CONTRIBUTING.md)
