//// Check the settings a service passes to a pool.

import dream_postgres/config.{default_config, get_connection_settings}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import snippets/busy_service.{busy_service}

pub fn tests() -> TestSuite {
  describe("config", [
    it("sets the busy service connection count", fn() {
      // Act
      let settings = default_config() |> busy_service |> get_connection_settings

      // Assert
      settings.pool_size
      |> should
      |> be_equal(20)
      |> or_fail_with("Expected twenty pool members")
    }),
  ])
}
