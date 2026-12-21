//// A connection with no database: the connection of a recorder in
//// playback mode on an empty recording.

import dream_postgres/config.{default_config, record}
import dream_postgres/pool.{
  type Connection, create_named_connection, create_pool_name, start_pool,
}
import dream_postgres/recorder.{start_recorder}
import dream_postgres/recording.{Recording, format_recording}
import fixtures/recording_paths.{unique}
import gleam/result.{lazy_unwrap, map_error, try}
import gleam/string.{inspect}
import simplifile.{create_directory_all, write}

/// The directory of the empty recordings.
const directory = "build/no_database_recordings"

/// A connection with no database, owned by the calling process: each
/// request that reaches the recording fails with `RequestNotRecorded`,
/// and no transaction is aborted. When the empty recording cannot be
/// written or the recorder does not start, the connection is the handle
/// of a pool name that no pool has, so each request fails with
/// `PoolStopped` and the test that uses it fails.
///
/// ## Example
///
/// ```gleam
/// verify(no_database.connection(), [boot_checks.queries()])
/// ```
pub fn connection() -> Connection {
  let path = unique(in: directory, name: "empty")
  {
    use Nil <- try(
      create_directory_all(directory)
      |> map_error(inspect),
    )
    use Nil <- try(
      write(path, format_recording(Recording(entries: [])))
      |> map_error(inspect),
    )
    use test_recorder <- try(
      recorder.recorder(file: path)
      |> start_recorder
      |> map_error(inspect),
    )
    default_config()
    |> record(test_recorder)
    |> start_pool
    |> map_error(inspect)
  }
  |> lazy_unwrap(fn() {
    create_named_connection(create_pool_name("no_database"))
  })
}
