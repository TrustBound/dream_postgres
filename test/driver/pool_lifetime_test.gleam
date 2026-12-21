//// Observe pool startup, identity and shutdown on public sessions.

import dream_postgres/error.{
  CatalogProcessDown, InvalidConfig, InvalidHealthCheckInterval, PoolStopped,
}
import dream_postgres/raw.{Base, TypeDescription}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import driver/servers.{type Server, driver_servers}
import fixtures/catalog_race.{BuiltIns}
import fixtures/catalog_restart.{restart_catalog_on}
import fixtures/pool_lifetime.{
  Lifetime, read_absent, read_closed, read_duplicate, read_integer,
  read_interrupted_wait, read_invalid_interval, read_invalid_size, read_restart,
  read_simultaneous, read_termination,
}

import gleam/int.{to_string}
import gleam/list.{map}

/// Monitor the catalog and backend lifetime of each role.
pub fn tests() -> TestSuite {
  describe("pool lifetime", [
    group("catalog lifetime", map(driver_servers(), server_tests)),
    it("refuses an already queued query if its manager dies", fn() {
      // Act
      let answer = read_interrupted_wait()
      // Assert
      answer
      |> should
      |> be_equal(Ok(PoolStopped))
      |> or_fail_with("Expected the original waiter to see PoolStopped")
    }),
    it("keeps both roles, backends and catalogs separate", fn() {
      // Act
      let result = read_simultaneous()
      // Assert
      result
      |> should
      |> be_equal(
        Ok(Lifetime("dream", "dream_trust", True, [BuiltIns, BuiltIns])),
      )
      |> or_fail_with(
        "Expected two distinct backends and one catalog load per pool",
      )
    }),
    it("uses the configured role and a new catalog after a restart", fn() {
      // Act
      let result = read_restart()
      // Assert
      result
      |> should
      |> be_equal(
        Ok(Lifetime("dream_trust", "dream_trust", True, [BuiltIns, BuiltIns])),
      )
      |> or_fail_with(
        "Expected a new backend and catalog with the original role",
      )
    }),
    it("refuses a duplicate name without replacing its owner", fn() {
      // Act
      let result = read_duplicate()
      // Assert
      result
      |> should
      |> be_equal(Ok("dream"))
      |> or_fail_with("Expected the original session to remain accessible")
    }),
    it("refuses a zero sized child under supervision", fn() {
      // Act
      let result = read_invalid_size()
      // Assert
      result
      |> should
      |> be_equal(Ok(Nil))
      |> or_fail_with("Expected the supervisor to refuse the child")
    }),
    it("refuses a zero health interval before startup", fn() {
      // Act
      let result = read_invalid_interval()
      // Assert
      result
      |> should
      |> be_equal(Ok(InvalidConfig(InvalidHealthCheckInterval(0))))
      |> or_fail_with("Expected the invalid interval to be reported")
    }),
    it("refuses a query and a hold through an unused name", fn() {
      // Act
      let result = read_absent()
      // Assert
      result
      |> should
      |> be_equal(Ok(#(PoolStopped, PoolStopped)))
      |> or_fail_with("Expected two typed failures")
    }),
    it("sends Terminate when the owner exits normally", fn() {
      // Act
      let result = read_termination()
      // Assert
      result
      |> should
      |> be_equal(Ok(<<"X", 4:32>>))
      |> or_fail_with("Expected the PostgreSQL Terminate frame")
    }),
  ])
}

fn server_tests(server: Server) {
  group("PostgreSQL " <> to_string(server.version), [
    it("describes the int4 result to the interceptor", fn() {
      // Act
      let answer = read_integer(server.port)
      // Assert
      answer
      |> should
      |> be_equal(Ok([TypeDescription(23, "pg_catalog", "int4", Base)]))
      |> or_fail_with("Expected the complete int4 description")
    }),
    it("ends the old catalog and starts a replacement", fn() {
      // Act
      let answer = restart_catalog_on(server.port)
      // Assert
      answer
      |> should
      |> be_equal(Ok(#(CatalogProcessDown, 42)))
      |> or_fail_with("Expected the old lookup to fail and the new one to work")
    }),
    it("cannot look up a query type after shutdown", fn() {
      // Act
      let answer = read_closed(server.port)
      // Assert
      answer
      |> should
      |> be_equal(Ok(PoolStopped))
      |> or_fail_with("Expected a stopped pool to reject the new query")
    }),
  ])
}
