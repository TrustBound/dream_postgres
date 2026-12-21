import dream_postgres/advanced_guide_snippets_test
import dream_postgres/boot_check_test
import dream_postgres/client_test
import dream_postgres/codec_mapping_test
import dream_postgres/codec_parity_test
import dream_postgres/codec_probe_test
import dream_postgres/codec_test
import dream_postgres/composite_codecs_test
import dream_postgres/config_test
import dream_postgres/copy_stream_test
import dream_postgres/copy_test
import dream_postgres/document_links_test
import dream_postgres/driver_executor_test
import dream_postgres/error_test
import dream_postgres/geometry_range_codecs_test
import dream_postgres/geometry_test
import dream_postgres/guide_snippets_test
import dream_postgres/interceptor_test
import dream_postgres/json_test
import dream_postgres/listener_test
import dream_postgres/match_test
import dream_postgres/network_codecs_test
import dream_postgres/network_test
import dream_postgres/normalize_test
import dream_postgres/number_and_path_codecs_test
import dream_postgres/numeric_codec_test
import dream_postgres/pool_options_test
import dream_postgres/pool_test
import dream_postgres/posix_test
import dream_postgres/query_test
import dream_postgres/query_timeout_test
import dream_postgres/range_test
import dream_postgres/raw_test
import dream_postgres/read_parameter_test
import dream_postgres/reader_snippets_test
import dream_postgres/reconnect_test
import dream_postgres/recorder_test
import dream_postgres/recording_test
import dream_postgres/row_test
import dream_postgres/runner_test
import dream_postgres/secrets_test.{recording_tests}
import dream_postgres/server_text_test
import dream_postgres/sql_state_test
import dream_postgres/supervision_test
import dream_postgres/table_test
import dream_postgres/text_form_test
import dream_postgres/text_search_test
import dream_postgres/text_search_vector_codecs_test
import dream_postgres/tid_test
import dream_postgres/time_codecs_test
import dream_postgres/time_test
import dream_postgres/transaction_test
import dream_postgres/url_test
import dream_postgres/vector_test
import dream_test/coverage.{json_path, minimum_percent, show_missing}
import dream_test/reporters/bdd
import dream_test/reporters/progress
import dream_test/runner.{
  exit_on_failure, progress_reporter, results_reporters, run,
}
import driver/driver_test_main.{suites}

pub fn main() {
  runner.new([
    transaction_test.tests(),
    pool_test.tests(),
    config_test.tests(),
    vector_test.tests(),
    network_test.tests(),
    time_test.tests(),
    tid_test.tests(),
    text_search_test.tests(),
    range_test.tests(),
    geometry_test.tests(),
    sql_state_test.tests(),
    posix_test.tests(),
    error_test.tests(),
    codec_test.tests(),
    codec_parity_test.tests(),
    numeric_codec_test.tests(),
    number_and_path_codecs_test.tests(),
    json_test.tests(),
    time_codecs_test.tests(),
    network_codecs_test.tests(),
    geometry_range_codecs_test.tests(),
    text_search_vector_codecs_test.tests(),
    row_test.tests(),
    query_test.tests(),
    url_test.tests(),
    composite_codecs_test.tests(),
    runner_test.tests(),
    supervision_test.tests(),
    reconnect_test.tests(),
    codec_probe_test.tests(),
    text_form_test.tests(),
    codec_mapping_test.unit_tests(),
    codec_mapping_test.tests(),
    server_text_test.tests(),
    driver_executor_test.mapping_tests(),
    driver_executor_test.tests(),
    client_test.unit_tests(),
    client_test.tests(),
    interceptor_test.unit_tests(),
    interceptor_test.tests(),
    raw_test.unit_tests(),
    raw_test.tests(),
    copy_stream_test.tests(),
    copy_test.tests(),
    read_parameter_test.tests(),
    table_test.tests(),
    reader_snippets_test.tests(),
    recording_test.tests(),
    recording_tests(),
    secrets_test.tests(),
    match_test.tests(),
    normalize_test.tests(),
    recorder_test.tests(),
    pool_options_test.unit_tests(),
    pool_options_test.tests(),
    query_timeout_test.tests(),
    listener_test.mapping_tests(),
    listener_test.tests(),
    boot_check_test.unit_tests(),
    boot_check_test.tests(),
    document_links_test.tests(),
    guide_snippets_test.tests(),
    advanced_guide_snippets_test.unit_tests(),
    advanced_guide_snippets_test.tests(),
    ..suites()
  ])
  |> progress_reporter(progress.new())
  |> results_reporters([bdd.new()])
  |> runner.coverage(
    coverage.new()
    |> show_missing()
    |> minimum_percent(100.0)
    |> json_path("build/coverage/coverage.json"),
  )
  |> exit_on_failure()
  |> run()
}
