<div align="center">
  <img src="https://raw.githubusercontent.com/TrustBound/dream/main/ricky_and_lucy.png" alt="Ricky Moony and Lucy, a moon shaped mascot for Dream with the star shaped mascot for Gleam, each with cute cartoon eyes and a smile" width="200">

<b>Type-safe PostgreSQL for Gleam. Checked before it runs.</b>

</div>

<br />

<div align="center">
  <a href="https://hex.pm/packages/dream_postgres"><img src="https://img.shields.io/hexpm/v/dream_postgres" alt="Hex Package"></a>
  <a href="https://github.com/TrustBound/dream_postgres/releases"><img src="https://img.shields.io/github/v/release/TrustBound/dream_postgres?label=Release" alt="Latest Release"></a>
  <a href="https://hexdocs.pm/dream_postgres"><img src="https://img.shields.io/badge/hex-docs-lightgreen.svg" alt="HexDocs"></a>
  <a href="https://github.com/TrustBound/dream_postgres/actions/workflows/ci.yml?query=branch%3Amain"><img src="https://img.shields.io/endpoint?url=https://raw.githubusercontent.com/TrustBound/dream_postgres/badges/coverage.json" alt="Coverage"></a>
  <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/LICENSE.md"><img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="MIT License"></a>
  <a href="https://gleam.run"><img src="https://img.shields.io/badge/gleam-%E2%9C%A8-ffaff3" alt="Gleam"></a>
</div>

<br />

## What is Dream Postgres?

Dream Postgres connects your Gleam app to PostgreSQL and keeps it honest. Write the SQL you already know and get typed results back. When a change to your schema breaks a query, your app tells you the moment it starts, not when a customer finds it. It's secure by default, it keeps your connections healthy, and your tests can run without a database at all.

## Features

### Queries checked before they run

Plain SQL with typed parameters and rows, checked against your real database. [Read more](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/boot-check.md).

| Feature                    | What you get                                                                   |
| -------------------------- | ------------------------------------------------------------------------------ |
| ✍️ **Plain SQL**           | Write the SQL you already know, with typed parameters and typed rows           |
| 🚦 **Boot check**          | Every query is checked against the live database when your app starts          |
| 🔎 **Checked on each run** | Each parameter and column is checked against the server's types before it runs |
| 🏷️ **Named queries**       | An error or a trace span names the query it came from                          |

### Tests without a database

Record a test's queries once, then play them back in every run. [Read more](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/recorded-queries.md).

| Feature                  | What you get                                                                     |
| ------------------------ | -------------------------------------------------------------------------------- |
| 🎙️ **Recorded queries**  | Tests of database code that run with no PostgreSQL                               |
| 🔐 **Secrets stay out**  | Passwords and tokens are replaced before they reach a recording, error or span   |
| 🧰 **Interceptors**      | Change, log, answer or refuse any query, in tests or in production               |

### Transactions

Transactions you can read, with the PostgreSQL features you reach for. [Read more](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/transactions.md).

| Feature                     | What you get                                                          |
| --------------------------- | --------------------------------------------------------------------- |
| 🔗 **Steps and checks**     | A transaction is a pipe of steps and checks                           |
| 🪜 **Savepoints**           | Roll back part of a transaction and keep going                        |
| 🧱 **Isolation levels**     | Serializable, repeatable read or read committed, per transaction      |
| 🔁 **Safe to run again**    | A deadlock or a serialization failure is a `Retry` error              |

### Types

The PostgreSQL types your schema uses, and your own. [Read more](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/codecs.md).

| Feature                  | What you get                                                                 |
| ------------------------ | ---------------------------------------------------------------------------- |
| 📦 **Built-in types**    | JSON, arrays, ranges, dates and times, network addresses, geometry and more  |
| 🧩 **Extensions**        | hstore, citext and pgvector                                                  |
| 🏗️ **Your own types**    | Enums, composite types and custom codecs                                     |

### Connections

Secure by default, and built to keep running. [Read more](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/connecting.md).

| Feature                  | What you get                                                                 |
| ------------------------ | ---------------------------------------------------------------------------- |
| 🔒 **TLS by default**    | The certificate and the host are checked, with libpq's `sslmode` settings    |
| 🔑 **SCRAM logins**      | SCRAM-SHA-256 with channel binding, MD5 or a cleartext password              |
| 🏊 **Supervised pool**   | Alone or under your supervisor, with reconnects and health checks            |
| ⏱️ **Deadlines**         | A query that runs too long is cancelled, and its connection stays usable     |

### Beyond queries

The rest of PostgreSQL, in the same style. [Read more](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/copy.md).

| Feature                   | What you get                                                        |
| ------------------------- | ------------------------------------------------------------------- |
| 🚚 **Binary COPY**        | Load and read many rows at once                                     |
| 📣 **LISTEN and NOTIFY**  | Get the notifications of a channel                                  |
| 📈 **OpenTelemetry**      | A span for each query                                               |
| 🧾 **Full errors**        | Every field PostgreSQL sends, with a kind from Dream Errors         |

## A Quick Example

Read each row into a value with a row reader, then run a query with a parameter.

### A row reader for users <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/user_row.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a> <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/queries.md#a-row-reader-for-users-"><img align="right" alt="Guide: Queries" title="Guide: Queries" src="https://img.shields.io/badge/%F0%9F%93%96_read-guide-blue.svg?style=flat-square"></a>

```gleam
import dream_postgres/codec.{int, text}
import dream_postgres/row.{type Row, column, row}

pub type User {
  User(id: Int, email: String, name: String)
}

/// Reads the columns id, email and name, in this order, into a User.
pub fn user_row() -> Row(User) {
  use id <- column(int)
  use email <- column(text)
  use name <- column(text)
  row(User(id:, email:, name:))
}
```

### Find a user by email <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/find_user.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a> <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/queries.md#find-a-user-by-email-"><img align="right" alt="Guide: Queries" title="Guide: Queries" src="https://img.shields.io/badge/%F0%9F%93%96_read-guide-blue.svg?style=flat-square"></a>

```gleam
import dream_errors.{type Error}
import dream_postgres/codec.{text}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection}
import dream_postgres/query.{load_optional_row, named, parameter, query}
import gleam/option.{type Option}
import snippets/user_row.{type User, user_row}

/// Finds the user with an email, if there is one.
pub fn find_user(
  email: String,
  connection: Connection,
) -> Result(Option(User), Error(PostgresError)) {
  "SELECT id, email, name FROM users WHERE email = $1"
  |> query
  |> named("user.find")
  |> parameter(text, email)
  |> load_optional_row(user_row(), connection)
}
```

**Run this:** `find_user(connection, "ada@example.com")` → `Ok(Some(User(id: 1, email: "ada@example.com", name: "Ada")))`, or `Ok(None)` when no user has that email.

## Installation

```sh
gleam add dream_postgres dream_errors
```

## Guides

- [Getting started](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/getting-started.md): start a pool, make tables, store a user and read users back
- [Connecting to PostgreSQL](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/connecting.md): the config, TLS, a supervised pool, reconnects, PgBouncer, notices and pool events
- [Connect with TLS](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/tls.md) covers modes, private authorities and connection errors
- [Pool tuning](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/pool-tuning.md): the pool size, the checkout timeout, the query timeout and the other times of the pool
- [Queries](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/queries.md): build a query, read its rows, run it, and handle its errors
- [Transactions](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/transactions.md): steps, checks, isolation, savepoints, a commit that rolls back, and a rollback that fails
- [Codecs](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/codecs.md): every codec with its PostgreSQL types, and enums, JSON, custom and composite codecs
- [COPY](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/copy.md): load and read many rows with binary `COPY`
- [LISTEN and NOTIFY](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/listen-notify.md): get the notifications of a channel
- [Tracing](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/tracing.md): OpenTelemetry spans of each query
- [Interceptors](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/interceptors.md): change, log or answer each query
- [Recorded queries](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/recorded-queries.md): record the queries of a test once, and play them back with no database
- [Boot check](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/boot-check.md): check every query against the database when the app starts
- [Upgrading to 3.0.0](https://github.com/TrustBound/dream_postgres/blob/3.0.0/docs/guides/upgrading-to-3.md): move from the Pog-based 2.x to the new client
- [API reference](https://hexdocs.pm/dream_postgres): every module and function on HexDocs

## Requirements

- Gleam 1.19.2 or newer, on the Erlang target.
- Erlang/OTP 28.
- PostgreSQL 16, 17, 18 or 19.

## About Dream

[Dream](https://github.com/TrustBound/dream) is a collection of Gleam packages for building production web applications. Each package implements its standards completely, shares the same naming and style as the others, and is fully tested. TrustBound builds Dream for its own production systems and shares it in the hope that it helps yours.

Dream Postgres works on its own. You don't need the rest of Dream to use it.

## Contributing

See the [Contributing Guide](https://github.com/TrustBound/dream_postgres/blob/3.0.0/CONTRIBUTING.md).

## License

MIT, see [LICENSE.md](https://github.com/TrustBound/dream_postgres/blob/3.0.0/LICENSE.md)

---

<div align="center">
  <sub>Built in Gleam, on the BEAM, by the <a href="https://github.com/trustbound/dream">Dream Team</a> ❤️</sub>
</div>
