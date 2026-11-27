//// The two steps before a replay: apply the proxy's migrations to the
//// bench server, and make the workload file from the fixture files with
//// a Describe of each statement on that server.

import bench/describe.{describe_statements, distinct_statements}
import bench/fixture.{type FixtureError, read_fixture_directory}
import bench/migrations.{type MigrationError, apply_migrations, read_migrations}
import bench/settings.{type SettingsError, bench_server, connection_config}
import bench/workload.{
  type Parameter, type Workload, type WorkloadError, Generated, Recorded,
  ResetStep, Reused, RunStep, SkippedStep, write_workload,
}
import bench/workload_maker.{make_workload}
import dream_postgres/driver/catalog.{
  start as start_catalog, stop as stop_catalog,
}
import dream_postgres/driver/connection.{
  type ConnectError, type Connection, start as start_connection,
  stop as stop_connection,
}
import gleam/list.{fold}
import gleam/option.{None}
import gleam/otp/actor.{type StartError}
import gleam/result.{map_error, try}

/// Why a setup step stopped.
pub type SetupError {
  SetupSettingsRefused(error: SettingsError)
  SetupNotConnected(error: ConnectError)
  MigrationsFailed(error: MigrationError)
  FixturesUnreadable(error: FixtureError)
  CatalogNotStarted(error: StartError)
  WorkloadNotWritten(error: WorkloadError)
}

/// The counts of a workload, for the terminal.
pub type WorkloadSummary {
  WorkloadSummary(
    sessions: Int,
    run_steps: Int,
    reset_steps: Int,
    skipped_steps: Int,
    generated_values: Int,
    reused_values: Int,
    recorded_values: Int,
  )
}

/// Applies each migration of a directory to the bench server.
///
/// ## Parameters
///
/// - `migrations_directory`: the proxy's `sql/migrations`
///
/// ## Returns
///
/// - `Ok(count)`: the number of migrations that ran
/// - `Error(SetupError)`: the server could not be reached, or a migration
///   failed
pub fn run_migrate(migrations_directory: String) -> Result(Int, SetupError) {
  use migrations <- try(
    read_migrations(migrations_directory) |> map_error(MigrationsFailed),
  )
  use connection <- try(start_setup_connection())
  let applied =
    apply_migrations(connection, migrations, 120_000)
    |> map_error(MigrationsFailed)
  stop_connection(connection)
  applied
}

/// Makes the workload file: reads the fixture files, describes each
/// distinct statement on the bench server, and writes the workload.
///
/// ## Parameters
///
/// - `fixture_directory`: the proxy's `test/fixtures/db`
/// - `workload_path`: the workload file to write
/// - `seed`: the seed of the generated values
///
/// ## Returns
///
/// - `Ok(WorkloadSummary)`: the counts of the written workload
/// - `Error(SetupError)`: a file or the server failed
pub fn run_make_workload(
  fixture_directory: String,
  workload_path: String,
  seed: Int,
) -> Result(WorkloadSummary, SetupError) {
  use fixtures <- try(
    read_fixture_directory(fixture_directory) |> map_error(FixturesUnreadable),
  )
  use connection <- try(start_setup_connection())
  let made = {
    use type_catalog <- try(start_catalog(None) |> map_error(CatalogNotStarted))
    let shapes =
      describe_statements(
        connection,
        type_catalog,
        distinct_statements(fixtures),
        30_000,
      )
    stop_catalog(type_catalog)
    let workload = make_workload(fixtures, shapes, seed, fixture_directory)
    use Nil <- try(
      write_workload(workload, workload_path) |> map_error(WorkloadNotWritten),
    )
    Ok(summarize(workload))
  }
  stop_connection(connection)
  made
}

fn start_setup_connection() -> Result(Connection, SetupError) {
  use config <- try(
    connection_config(bench_server(), "dream_postgres_bench_setup", None)
    |> map_error(SetupSettingsRefused),
  )
  start_connection(config) |> map_error(SetupNotConnected)
}

/// Counts the steps and the value sources of a workload.
///
/// ## Parameters
///
/// - `workload`: the workload
///
/// ## Returns
///
/// The counts.
pub fn summarize(workload: Workload) -> WorkloadSummary {
  let empty = WorkloadSummary(0, 0, 0, 0, 0, 0, 0)
  fold(workload.sessions, empty, fn(summary, session) {
    fold(
      session.steps,
      WorkloadSummary(..summary, sessions: summary.sessions + 1),
      fn(summary, step) {
        case step {
          RunStep(parameters:, ..) ->
            fold(
              parameters,
              WorkloadSummary(..summary, run_steps: summary.run_steps + 1),
              count_source,
            )
          ResetStep(..) ->
            WorkloadSummary(..summary, reset_steps: summary.reset_steps + 1)
          SkippedStep(..) ->
            WorkloadSummary(..summary, skipped_steps: summary.skipped_steps + 1)
        }
      },
    )
  })
}

fn count_source(
  summary: WorkloadSummary,
  parameter: Parameter,
) -> WorkloadSummary {
  case parameter.source {
    Generated ->
      WorkloadSummary(..summary, generated_values: summary.generated_values + 1)
    Reused(..) ->
      WorkloadSummary(..summary, reused_values: summary.reused_values + 1)
    Recorded ->
      WorkloadSummary(..summary, recorded_values: summary.recorded_values + 1)
  }
}
