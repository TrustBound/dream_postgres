# Pool tuning

[README](../../README.md) > [Guides](../../README.md#guides) > Pool tuning

This guide explains how the pool hands out connections, and how the pool size and the two timeouts change that. It also shows the other times of the pool, and the times that you cannot change.

## Table of Contents

- [How a call gets a connection](#how-a-call-gets-a-connection)
- [Set the size and the timeouts](#set-the-size-and-the-timeouts)
- [The pool size](#the-pool-size)
- [The checkout timeout](#the-checkout-timeout)
- [The query timeout](#the-query-timeout)
- [Size the statement cache](#size-the-statement-cache)
- [Shut down the pool](#shut-down-the-pool)
- [What the pool does between calls](#what-the-pool-does-between-calls)
- [Set the other times](#set-the-other-times)
- [The reconnect delays](#the-reconnect-delays)
- [Fixed times](#fixed-times)
- [Watch the pool](#watch-the-pool)

## How a call gets a connection

A pool has `set_pool_size` connections. Each call of `all`, `one`, `load_optional_row`, `affected` or `run_sql` holds one connection for its run, and gives it back when the run ends. A transaction holds one connection from `BEGIN` to `COMMIT` or `ROLLBACK`. `run_with_connection` holds one connection for its whole callback.

When no connection is free, the call waits in a queue, oldest first. It gets the next connection that comes free, or an error when its wait passes the checkout timeout.

## Set the size and the timeouts

### A pool for many short queries <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/busy_service.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_postgres/config.{
  type Config, TimeoutAfter, set_checkout_timeout, set_pool_size,
  set_query_timeout,
}

/// A pool for a service with many short queries: 20 connections, at most
/// 2 seconds for each query, and at most 500 ms of wait for a free
/// connection.
pub fn busy_service(config: Config) -> Config {
  config
  |> set_pool_size(20)
  |> set_query_timeout(TimeoutAfter(milliseconds: 2000))
  |> set_checkout_timeout(500)
}
```

## The pool size

`set_pool_size` sets the number of connections. The default is 10, and a size below 1 is an `Invalid` error from `start_pool`.

Each connection is one session on the server. The server refuses a session above its `max_connections` setting. So the sizes of all pools on all instances of your app, added together, must stay below that setting, with space for the sessions of other clients.

A call holds its connection while it runs. A transaction or a `run_with_connection` callback holds its connection also while your code runs between its queries. Keep slow work, such as a call to another service, out of a transaction, so that the connection comes back sooner.

## The checkout timeout

`set_checkout_timeout` sets the longest time that a call waits for a free connection. The default is 5000 ms. A value below 1 is an `InvalidConfig` error at `start_pool` and at `create_pool_child`, with the fault `InvalidCheckoutTimeout`. Nothing starts.

When the wait passes, the call fails with `NoConnection`, an `Unavailable` error with the message "no database connection was free in time". The pool sends a `Refused` event.

While no connection is connected and the last connect failed, a call does not wait. It gets that connect error at once, as an `Unavailable` error.

## The query timeout

`set_query_timeout` sets the longest time that one query, or one command of a transaction, may take. It takes a `QueryTimeout`: `TimeoutAfter(milliseconds:)`, or `NoTimeout`. The default is `TimeoutAfter(milliseconds: 5000)`.

When the time passes, the client asks the server to cancel the query. The call fails with the reason `error.QueryTimeout`, and the kind of the error is `dream_errors.Timeout`. The message is "the query did not finish in time". When the server does not confirm the cancel, the message also says "the server did not confirm that it stopped".

With `NoTimeout`, the client sets no deadline and sends no cancel. The call waits until the server answers, or until the connection ends. Use it for work that can take far longer than a query of the app, such as a migration that builds an index. A timeout of the server, such as `statement_timeout`, still applies.

### Let migrations run with no query timeout <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/migration_config.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_postgres/config.{type Config, NoTimeout, set_query_timeout}

/// The config of the pool that runs the migrations: a migration such as
/// `CREATE INDEX CONCURRENTLY` can take far longer than a query of the
/// app.
pub fn migration_config(config: Config) -> Config {
  config
  |> set_query_timeout(NoTimeout)
}
```

A `TimeoutAfter` below 1 is an `InvalidConfig` error at `start_pool` and at `create_pool_child`, with the fault `InvalidQueryTimeout`. Nothing starts.

A cancel that takes more than the cancel timeout, 2 seconds by default, stops, and the pool closes and replaces the connection. Each statement of a transaction has its own query timeout.

## Size the statement cache

Each connection keeps its own prepared statements. With the defaults of 10 connections and 512 entries per connection, a full pool can hold 5,120 entries. A statement that runs on several connections occupies an entry on each. Different SQL text also takes a separate entry. Bind values as parameters so the SQL stays the same between calls.

Compare the number of frequently reused statements per connection with the space available on the server. When the cache fills, the driver closes the least recently used statement to make room. If the same queries keep getting prepared, check for SQL that changes with each request before raising the size. Set the per-connection size with `set_statement_cache(CacheStatements(limit: n))`. A value below one gives `InvalidStatementCacheLimit`.

A pooler in transaction mode can route the next transaction to a different server session. Use [the tested PgBouncer config](connecting.md#pgbouncer-and-the-statement-cache) with `NoStatementCache` to prepare an unnamed statement on each run. A [listener](listen-notify.md) needs a persistent session of its own.

## Shut down the pool

Stop accepting work and let active transactions finish before stopping the pool. Pass the original pooled connection to `stop_pool`. A connection borrowed inside a callback cannot stop its owner. The pool gives active calls up to five seconds to finish, closes its connections and stops its recorder if it has one. Stop independent listeners separately.

When a callback raises and the caller catches that exception, the pool still takes the connection back. It rolls back any open transaction before another caller can use the session. The original exception reaches the caller.

A network interruption can prevent the server from seeing a client close its socket. PostgreSQL can then show an idle session waiting for client input after the local process has exited. Compare the session’s backend ID and last state change with the outage and the client’s open sockets. Check the server’s TCP keepalive settings when investigating how long that session remains visible. A query timeout does not tell you when the server detects a lost connection.

## What the pool does between calls

When a call gives back a connection, the pool rolls back a transaction that the call left open, before it hands the connection out again.

The pool also does a health check on each connection that was free and unused for a whole interval. A connection that a call used in the interval proved itself, so the check skips it.

A connection that fails the rollback or the health check is stopped, and a new connection takes its slot. A connection that lost its session goes to no call until it is connected again.

## Set the other times

Five more settings change the times of the pool. Each time is in milliseconds:

| Setting | Time | Default |
|---|---|---|
| `set_connect_timeout` | Longest time of each TCP connect, TLS answer and TLS handshake | 5000 |
| `set_setup_timeout` | Longest time of one setup: the TCP connect, TLS and the login together | 10_000 |
| `set_cancel_timeout` | Longest time of a cancel after a query timeout | 2000 |
| `set_health_check_interval` | Interval between health checks | 30_000 |
| `set_return_rollback_timeout` | Longest time of the rollback when a call gives back a connection | 5000 |

A value below 1 is an `InvalidConfig` error at `start_pool` and at `create_pool_child`, with the fault `InvalidConnectTimeout`, `InvalidSetupTimeout`, `InvalidCancelTimeout`, `InvalidHealthCheckInterval` or `InvalidReturnRollbackTimeout`. Nothing starts.

### A pool on a distant server <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/distant_server.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_postgres/config.{
  type Config, host, set_cancel_timeout, set_connect_timeout,
  set_health_check_interval, set_return_rollback_timeout, set_setup_timeout,
}

/// A pool on a server in another region: more time to connect and to log
/// in, less time for a cancel, and fewer health checks. Each time is in
/// milliseconds.
pub fn distant_server(config: Config) -> Config {
  config
  |> host("db.eu-west.example.com")
  |> set_connect_timeout(3000)
  |> set_setup_timeout(15_000)
  |> set_cancel_timeout(1000)
  |> set_health_check_interval(60_000)
  |> set_return_rollback_timeout(5000)
}
```

## The reconnect delays

`set_reconnect_delays` sets the delay of the first reconnect and the longest delay. The first delay doubles for each attempt up to the longest delay. The default is 100 ms, up to 10_000 ms. A first delay below 1, or a longest delay below the first, is an `InvalidConfig` error at `start_pool` and at `create_pool_child`, with the fault `InvalidReconnectDelays`. Nothing starts.

## Fixed times

These times are fixed in this version. No setting changes them.

| Time | Value |
|---|---|
| Longest time of a health check | 5 seconds |
| Longest time that a send waits while the server reads nothing | 5 seconds |
| Time that `stop_pool` gives the calls that hold a connection | 5 seconds |

## Watch the pool

The pool events show how busy the pool is. A `Waiting(count)` event says that a call found no free connection, and how many calls wait. A `Refused(error)` event says that a call got no connection. Many `Waiting` events with a high count can mean that the pool is too small, or that calls hold their connections too long. The [connecting guide](connecting.md#pool-events) shows how to get the events.
