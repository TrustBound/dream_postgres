//// Runs the unit tests of the bench. They need no server.

import dream_test/reporters/bdd
import dream_test/reporters/progress
import dream_test/runner
import fixture_test
import generate_test
import growth_test
import histogram_test
import workload_maker_test
import workload_test

/// Runs every suite and exits with 1 when a test fails.
pub fn main() -> Nil {
  runner.new([
    fixture_test.tests(),
    workload_maker_test.tests(),
    generate_test.tests(),
    workload_test.tests(),
    histogram_test.tests(),
    growth_test.tests(),
  ])
  |> runner.progress_reporter(progress.new())
  |> runner.results_reporters([bdd.new()])
  |> runner.exit_on_failure()
  |> runner.run()
  Nil
}
