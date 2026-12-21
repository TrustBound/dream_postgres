import dream_errors.{type Error}
import dream_postgres/error.{type PostgresError}
import dream_postgres/normalize.{
  apply_normalizer, create_timestamp_normalizer, create_uuid_normalizer,
}
import dream_postgres/recorder.{
  type Mode, type Recorder, create_sql_and_parameters_key, intercept, match_on,
  mode, recorder, start_recorder,
}

/// Starts the recorder of the test that creates an API key. The test
/// gives the mode, which it reads from its own config.
pub fn start_api_key_recorder(
  recorder_mode: Mode,
) -> Result(Recorder, Error(PostgresError)) {
  let ids = create_uuid_normalizer(keep: [])
  let times = create_timestamp_normalizer(window_days: 400)
  recorder(file: "test/recordings/api_key_create.json")
  |> mode(recorder_mode)
  |> match_on(create_sql_and_parameters_key)
  |> intercept(fn(request, next) { apply_normalizer(request, ids, next) })
  |> intercept(fn(request, next) { apply_normalizer(request, times, next) })
  |> start_recorder
}
