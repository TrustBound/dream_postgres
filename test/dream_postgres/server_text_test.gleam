//// The connection of `server_text`, which reads the server's own encoding
//// as bytes, on a UTF-8 and an EUC_JP database of PostgreSQL 16.

import dream_postgres/config.{database, password}
import dream_test/matchers.{be_equal, be_error, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import driver/servers.{first_driver_server}
import fixtures/query_tree_queries.{
  euc_jp_column_query, euc_jp_cut, euc_jp_cut_query, euc_jp_name, utf8_cut,
  utf8_cut_query,
}
import fixtures/server_pools
import matchers/contain_bytes.{contain_bytes}
import matchers/describe_with_server_text.{describe_with_server_text}
import matchers/extract_column_names.{extract_column_names}
import matchers/extract_described.{extract_described}
import matchers/extract_description_columns.{extract_description_columns}
import matchers/have_kind_name.{have_kind_name}
import snippets/query_tree_bytes.{query_tree_bytes}

/// The tests of the `server_text` connection.
pub fn tests() -> TestSuite {
  describe("server_text", [
    it("keeps a character that PostgreSQL cut as its bytes", fn() {
      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> query_tree_bytes(utf8_cut_query)

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> contain_bytes(utf8_cut)
      |> or_fail_with("Expected the cut character as its UTF-8 bytes")
    }),
    it("gives the query tree of an EUC_JP database in EUC_JP bytes", fn() {
      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> database("dream_euc_jp")
        |> query_tree_bytes(euc_jp_cut_query)

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> contain_bytes(euc_jp_cut)
      |> or_fail_with("Expected the cut character as its EUC_JP bytes")
    }),
    it("gives a column name of an EUC_JP database in EUC_JP bytes", fn() {
      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> database("dream_euc_jp")

      // Assert
      actual_value
      |> should
      |> describe_with_server_text(euc_jp_column_query)
      |> be_ok()
      |> extract_described()
      |> extract_description_columns()
      |> extract_column_names()
      |> be_equal([euc_jp_name])
      |> or_fail_with("Expected the column name 日本語 in EUC_JP")
    }),
    it("gives a statement that PostgreSQL refuses as a failure", fn() {
      // Act
      let actual_value = server_pools.config(first_driver_server.port)

      // Assert
      actual_value
      |> should
      |> describe_with_server_text(<<"SELEC 1":utf8>>)
      |> be_error()
      |> have_kind_name()
      |> be_equal("failed")
      |> or_fail_with("Expected the syntax error as a failure")
    }),
    it("gives a wrong password as unavailable, as a pool does", fn() {
      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> password("wrong")

      // Assert
      actual_value
      |> should
      |> describe_with_server_text(<<"SELECT 1":utf8>>)
      |> be_error()
      |> have_kind_name()
      |> be_equal("unavailable")
      |> or_fail_with("Expected the refused login as unavailable")
    }),
  ])
}
