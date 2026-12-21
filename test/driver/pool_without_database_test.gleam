//// Low-level checks of the defensive refusal on a playback pool.

import dream_postgres/internal/driver/pool/holds.{catalog, hold}
import dream_postgres/internal/driver/pool/pool_failure.{NoDatabase}
import dream_test/context.{setup}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit_context.{describe, it}
import driver/fake_server.{free_port}
import driver/server_pool.{
  type NamedPool, start_pool_without_database, stop_named_pool,
}
import gleam/result.{replace}

/// The tests of a pool with no database.
pub fn tests() -> TestSuite {
  describe(
    "under a supervisor",
    setup(
      setup: fn() { start_pool_without_database(free_port()) },
      teardown: stop_named_pool,
    ),
    [
      it("gives its catalog", fn(named: NamedPool) {
        // Act
        let actual_value =
          catalog(named.handle)
          |> replace(Nil)

        // Assert
        actual_value
        |> should
        |> be_equal(Ok(Nil))
        |> or_fail_with("Expected the catalog")
      }),
      it("refuses a hold with NoDatabase at once", fn(named: NamedPool) {
        // A wait of one minute would time the test out: the answer comes
        // at once.

        // Act
        let actual_value = hold(named.handle, 60_000, fn(_connection) { Nil })

        // Assert
        actual_value
        |> should
        |> be_equal(Error(NoDatabase))
        |> or_fail_with("Expected NoDatabase")
      }),
    ],
  )
}
