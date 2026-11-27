//// The command line of the bench. Each part runs on its own:
////
//// ```sh
//// gleam run -- migrate <migrations directory>
//// gleam run -- make-workload <fixture directory> <workload file> <seed>
//// gleam run -- replay <workload file> <results file>
//// gleam run -- hop <results file>
//// gleam run -- soak <seed> <results file>
//// ```
////
//// See bench/README.md for the server and the order of the parts.

import bench/hop.{type HopError, run_hop}
import bench/replay.{type ReplayError, comparison_plan, run_replay}
import bench/setup.{type SetupError, run_make_workload, run_migrate}
import bench/soak.{type SoakError, run_soak, soak_plan}
import gleam/int.{parse, to_string}
import gleam/io.{println, println_error}
import gleam/result.{map_error, replace, try}
import gleam/string.{inspect}

/// Why a command did not run or failed.
pub type CommandError {
  UsageRefused
  SeedNotAnInteger(text: String)
  SetupFailed(error: SetupError)
  ReplayFailed(error: ReplayError)
  HopFailed(error: HopError)
  SoakFailed(error: SoakError)
  SoakDidNotPass
}

@external(erlang, "bench_ffi", "plain_arguments")
fn plain_arguments() -> List(String)

@external(erlang, "bench_ffi", "halt")
fn halt(status: Int) -> Nil

const usage =
  "usage:
  gleam run -- migrate <migrations directory>
  gleam run -- make-workload <fixture directory> <workload file> <seed>
  gleam run -- replay <workload file> <results file>
  gleam run -- hop <results file>
  gleam run -- soak <seed> <results file>"

/// Runs the command of the arguments, and exits with 1 when it fails.
pub fn main() -> Nil {
  case run_command(plain_arguments()) {
    Ok(Nil) -> Nil
    Error(UsageRefused) -> {
      println_error(usage)
      halt(1)
    }
    Error(error) -> {
      println_error(inspect(error))
      halt(1)
    }
  }
}

/// Runs one command.
///
/// ## Parameters
///
/// - `arguments`: the arguments after `--`
///
/// ## Returns
///
/// - `Ok(Nil)`: the command ran, and a soak passed
/// - `Error(CommandError)`: the arguments are wrong, or the command failed
pub fn run_command(arguments: List(String)) -> Result(Nil, CommandError) {
  case arguments {
    ["migrate", migrations_directory] -> {
      use count <- try(
        run_migrate(migrations_directory) |> map_error(SetupFailed),
      )
      println("applied " <> to_string(count) <> " migrations")
      Ok(Nil)
    }
    ["make-workload", fixture_directory, workload_path, seed_text] -> {
      use seed <- try(parse_seed(seed_text))
      use summary <- try(
        run_make_workload(fixture_directory, workload_path, seed)
        |> map_error(SetupFailed),
      )
      println(inspect(summary))
      Ok(Nil)
    }
    ["replay", workload_path, results_path] -> {
      use count <- try(
        run_replay(workload_path, results_path, comparison_plan())
        |> map_error(ReplayFailed),
      )
      println("wrote " <> to_string(count) <> " measurements")
      Ok(Nil)
    }
    ["hop", results_path] ->
      run_hop(results_path) |> replace(Nil) |> map_error(HopFailed)
    ["soak", seed_text, results_path] -> {
      use seed <- try(parse_seed(seed_text))
      use result <- try(
        run_soak(soak_plan(seed), results_path) |> map_error(SoakFailed),
      )
      soak_verdict(result.passed)
    }
    _other -> Error(UsageRefused)
  }
}

fn parse_seed(text: String) -> Result(Int, CommandError) {
  parse(text) |> map_error(fn(_nothing) { SeedNotAnInteger(text) })
}

fn soak_verdict(passed: Bool) -> Result(Nil, CommandError) {
  case passed {
    True -> Ok(Nil)
    False -> Error(SoakDidNotPass)
  }
}
