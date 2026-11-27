//// Applies the proxy's migrations to the bench server, in the order of
//// their file names. Each file has the cigogne sections
//// `--- migration:up`, `--- migration:down` and `--- migration:end`. Only
//// the up section runs, as one simple-query script.

import dream_postgres/driver/connection.{
  type Connection, type ScriptError, run_script, statement,
}
import gleam/list.{filter, length, sort, try_each, try_map}
import gleam/result.{map as map_ok, map_error, replace, try}
import gleam/string.{compare, ends_with, split_once}
import simplifile.{type FileError, read, read_directory}

const up_marker = "--- migration:up"

const down_marker = "--- migration:down"

/// One migration: its file name and the SQL of its up section.
pub type Migration {
  Migration(name: String, up_sql: String)
}

/// Why the migrations could not be read or applied.
pub type MigrationError {
  MigrationDirectoryUnreadable(path: String, error: FileError)
  MigrationUnreadable(path: String, error: FileError)
  /// The file has no up section before its down section.
  UpSectionMissing(name: String)
  /// The server refused the up section.
  MigrationRefused(name: String, error: ScriptError)
}

/// The SQL between `--- migration:up` and `--- migration:down`.
///
/// ## Parameters
///
/// - `text`: the text of a migration file
///
/// ## Returns
///
/// - `Ok(String)`: the up section
/// - `Error(Nil)`: the file has no up section before a down section
pub fn up_section(text: String) -> Result(String, Nil) {
  use #(_before, after_up) <- try(split_once(text, up_marker))
  use #(up, _after) <- map_ok(split_once(after_up, down_marker))
  up
}

/// Reads each `.sql` file of a directory, in the order of their names.
///
/// ## Parameters
///
/// - `directory`: the migration directory
///
/// ## Returns
///
/// - `Ok(migrations)`: the migrations, in order
/// - `Error(MigrationError)`: a file could not be read or has no up
///   section
pub fn read_migrations(
  directory: String,
) -> Result(List(Migration), MigrationError) {
  use names <- try(
    read_directory(directory)
    |> map_error(MigrationDirectoryUnreadable(directory, _)),
  )
  names
  |> filter(ends_with(_, ".sql"))
  |> sort(compare)
  |> try_map(read_migration(directory, _))
}

fn read_migration(
  directory: String,
  name: String,
) -> Result(Migration, MigrationError) {
  let path = directory <> "/" <> name
  use text <- try(read(path) |> map_error(MigrationUnreadable(path, _)))
  use up_sql <- map_ok(
    up_section(text) |> replace_error_with(UpSectionMissing(name)),
  )
  Migration(name:, up_sql:)
}

fn replace_error_with(
  outcome: Result(value, Nil),
  error: MigrationError,
) -> Result(value, MigrationError) {
  map_error(outcome, fn(_nothing) { error })
}

/// Runs the up section of each migration, in order, and stops at the
/// first one that the server refuses.
///
/// ## Parameters
///
/// - `connection`: a connection to the bench server
/// - `migrations`: the migrations, in order
/// - `deadline_milliseconds`: the longest time for one migration
///
/// ## Returns
///
/// - `Ok(count)`: the number of migrations that ran
/// - `Error(MigrationRefused(name, error))`: the first migration that
///   failed, and why
pub fn apply_migrations(
  connection: Connection,
  migrations: List(Migration),
  deadline_milliseconds: Int,
) -> Result(Int, MigrationError) {
  migrations
  |> try_each(fn(migration) {
    run_script(connection, statement(migration.up_sql), deadline_milliseconds)
    |> replace(Nil)
    |> map_error(MigrationRefused(migration.name, _))
  })
  |> replace(length(migrations))
}
