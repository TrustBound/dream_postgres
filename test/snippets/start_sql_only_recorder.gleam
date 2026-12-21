import dream_errors.{type Error}
import dream_postgres/error.{type PostgresError}
import dream_postgres/recorder.{
  type Mode, type Recorder, create_sql_key, match_on, mode, recorder,
  start_recorder,
}

/// A recorder that takes any parameters of the recorded SQL, for a test
/// whose parameters change in each run.
pub fn start_sql_only_recorder(
  recorder_mode: Mode,
) -> Result(Recorder, Error(PostgresError)) {
  recorder(file: "test/recordings/api_key_list.json")
  |> mode(recorder_mode)
  |> match_on(create_sql_key)
  |> start_recorder
}
