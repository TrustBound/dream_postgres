//// Observe the statement cache on PostgreSQL itself. Take a snapshot
//// with simple SQL so preparing the inspection cannot change that snapshot.

import dream_postgres/codec.{int, text}
import dream_postgres/config.{
  CacheStatements, set_pool_size, set_statement_cache,
}
import dream_postgres/pool.{start_pool, stop_pool}
import dream_postgres/query.{one, query, run_sql}
import dream_postgres/row.{single}
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import driver/servers.{first_driver_server}
import fixtures/server_pools.{config}
import gleam/list.{try_each}
import gleam/result.{try}

const first = "SELECT 1"

const second = "SELECT 2"

const third = "SELECT 3"

const fourth = "SELECT 4"

/// Each test starts a fresh pool and keeps exactly one server session.
pub fn tests() -> TestSuite {
  describe("dream_postgres/internal/driver/statement_cache", [
    check_cache(
      "finds a statement by its SQL",
      2,
      [first, first],
      "dream_postgres_1=SELECT 1",
    ),
    check_cache(
      "gives the first name dream_postgres_1",
      2,
      [first],
      "dream_postgres_1=SELECT 1",
    ),
    check_cache(
      "gives a new name each time",
      2,
      [first, second],
      "dream_postgres_1=SELECT 1,dream_postgres_2=SELECT 2",
    ),
    check_cache(
      "closes the least recently used statement first",
      3,
      [first, second, third, first, third, fourth],
      "dream_postgres_1=SELECT 1,dream_postgres_3=SELECT 3,dream_postgres_4=SELECT 4",
    ),
    check_cache(
      "keeps all statements while there is room",
      3,
      [first, second],
      "dream_postgres_1=SELECT 1,dream_postgres_2=SELECT 2",
    ),
    check_cache(
      "closes an evicted name before opening a replacement",
      1,
      [first, second],
      "dream_postgres_2=SELECT 2",
    ),
    check_cache(
      "prepares forgotten SQL with a fresh name",
      1,
      [first, second, first],
      "dream_postgres_3=SELECT 1",
    ),
    it(
      "recovers after the server already forgot a name and keeps unrelated SQL",
      fn() {
        // Act
        let observed = observe_cache(3, [first, second], reprepare)

        // Assert
        observed
        |> should
        |> be_ok
        |> be_equal("dream_postgres_2=SELECT 2,dream_postgres_3=SELECT 1")
        |> or_fail_with("Expected only the deallocated name to be replaced")
      },
    ),
  ])
}

fn check_cache(name, limit, statements, expected) {
  it(name, fn() {
    // Act
    let observed = observe_cache(limit, statements, read_snapshot)

    // Assert
    observed
    |> should
    |> be_ok
    |> be_equal(expected)
    |> or_fail_with("Expected the named statements on the same server session")
  })
}

fn observe_cache(limit, statements, inspect) {
  use pool <- try(
    config(first_driver_server.port)
    |> set_pool_size(1)
    |> set_statement_cache(CacheStatements(limit))
    |> start_pool,
  )
  let observed = load_cache(statements, inspect, pool)
  stop_pool(pool)
  observed
}

fn load_cache(statements, inspect, pool) {
  use Nil <- try(try_each(statements, run_statement(_, pool)))
  inspect(pool)
}

fn run_statement(sql, pool) {
  use _value <- try(one(query(sql), single(int), pool))
  Ok(Nil)
}

fn reprepare(pool) {
  use Nil <- try(run_sql("DEALLOCATE dream_postgres_1", pool))
  use Nil <- try(run_statement(first, pool))
  read_snapshot(pool)
}

fn read_snapshot(pool) {
  use Nil <- try(run_sql(
    "CREATE TEMP TABLE cache_snapshot AS SELECT name, statement FROM pg_prepared_statements",
    pool,
  ))
  one(
    query(
      "SELECT string_agg(name || '=' || statement, ',' ORDER BY name) FROM cache_snapshot",
    ),
    single(text),
    pool,
  )
}
