//// Check the settings a service passes to a pool.

import dream_postgres/config.{default_config, get_connection_settings, password}
import dream_postgres/url.{parse_database_url}
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/result.{map}
import gleam/string.{inspect}
import matchers/not_contain_text.{not_contain_text}
import snippets/busy_service.{busy_service}

pub fn tests() -> TestSuite {
  describe("config", [
    it("omits the assigned password from the printed config", fn() {
      // Arrange
      let settings = default_config() |> password("marker_only_745")

      // Act
      let output = inspect(settings)

      // Assert
      output
      |> should
      |> not_contain_text("marker_only_745")
      |> or_fail_with("Expected the config to keep the password out of logs")
    }),
    it("omits the URL password from the printed config", fn() {
      // Arrange
      let settings =
        parse_database_url("postgres://ada:marker_only_745@localhost/app")

      // Act
      let output = map(settings, inspect)

      // Assert
      output
      |> should
      |> be_ok()
      |> not_contain_text("marker_only_745")
      |> or_fail_with("Expected a parsed config without a visible password")
    }),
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
