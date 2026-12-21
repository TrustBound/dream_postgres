//// Decodes bytes that real servers sent, PostgreSQL 16 to 19, recorded
//// once in `test/driver/recorded`. Only a local replay peer is needed.
////
//// Each server got the same three requests from a plain TCP client:
////
//// - `<version>_startup.bin`: the answer to a StartupMessage for the user
////   `dream_trust`, with the startup parameter `_pq_.dream_test`, which no
////   server knows. It asks for protocol 3.0 on PostgreSQL 16 and 3.2 on the
////   others.
//// - `<version>_error.bin`: the answer to
////   `SELECT relname, 1/0 FROM pg_class LIMIT 1`.
//// - `<version>_rows.bin`: the answer to
////   `SELECT c.relname, NULL::int4, ''::text, ctid FROM pg_class c WHERE relname = 'pg_class'`.

import dream_postgres/raw.{ColumnDescription, Null, Text}
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/recorded_peer.{
  cancel, check_cuts, negotiate, read_cells, read_columns, read_error,
  read_version,
}
import gleam/int.{to_string}
import gleam/list.{map}

type Recording {
  Recording(
    version: Int,
    minor_version: Int,
    secret_key_length: Int,
    server_version: BitArray,
    startup_size: Int,
  )
}

/// The tests of the recorded bytes.
pub fn tests() -> TestSuite {
  describe("bytes recorded from real servers", map(recordings(), version_tests))
}

fn recordings() -> List(Recording) {
  [
    Recording(16, 0, 4, <<"16.16">>, 441),
    Recording(17, 0, 4, <<"17.12">>, 441),
    Recording(18, 2, 32, <<"18.7">>, 501),
    Recording(19, 2, 32, <<"19.0">>, 501),
  ]
}

fn version_tests(recording: Recording) {
  let version = recording.version
  group("PostgreSQL " <> to_string(version), [
    it("answers the unknown _pq_ parameter with NegotiateProtocolVersion", fn() {
      // Act
      let actual = negotiate(version)
      // Assert
      actual
      |> should
      |> be_ok
      |> be_equal(recording.minor_version)
      |> or_fail_with("Expected the recorded negotiation and version")
    }),
    it("uses the complete recorded key for cancellation", fn() {
      // Act
      let actual = cancel(version)
      // Assert
      actual
      |> should
      |> be_ok
      |> be_equal(recording.secret_key_length)
      |> or_fail_with("Expected the secret of the recorded protocol")
    }),
    it("reports its server_version", fn() {
      // Act
      let actual = read_version(version)
      // Assert
      actual
      |> should
      |> be_ok
      |> be_equal(recording.server_version)
      |> or_fail_with("Expected the recorded server_version")
    }),
    it(
      "ends every partial startup with socket closure and no protocol error",
      fn() {
        // Act
        let actual = check_cuts(version)
        // Assert
        actual
        |> should
        |> be_ok
        |> be_equal(recording.startup_size)
        |> or_fail_with("Expected every prefix to end in a closed socket")
      },
    ),
    it("sends the SQLSTATE of a division by zero", fn() {
      // Act
      let actual = read_error(version)
      // Assert
      actual
      |> should
      |> be_ok
      |> be_equal("22012")
      |> or_fail_with("Expected SQLSTATE 22012")
    }),
    it("describes a table column, a computed column and a system column", fn() {
      // Act
      let actual = read_columns(version)
      // Assert
      actual
      |> should
      |> be_ok
      |> be_equal([
        ColumnDescription(<<"relname">>, 19, -1, 1259, 2),
        ColumnDescription(<<"int4">>, 23, -1, 0, 0),
        ColumnDescription(<<"text">>, 25, -1, 0, 0),
        ColumnDescription(<<"ctid">>, 27, -1, 1259, -1),
      ])
      |> or_fail_with("Expected the four recorded columns")
    }),
    it("sends a value, a NULL and an empty value", fn() {
      // Act
      let actual = read_cells(version)
      // Assert
      actual
      |> should
      |> be_ok
      |> be_equal([Text(<<"pg_class">>), Null, Text(<<>>)])
      |> or_fail_with("Expected pg_class, NULL and an empty value")
    }),
  ])
}
