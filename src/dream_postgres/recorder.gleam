//// Record the queries of a test in one run, and play them back in the
//// next run with no database.
////
//// ### Record a test, then play it back <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/start_api_key_recorder.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
////
//// ```gleam
//// import dream_errors.{type Error}
//// import dream_postgres/error.{type PostgresError}
//// import dream_postgres/normalize.{
////   apply_normalizer, create_timestamp_normalizer, create_uuid_normalizer,
//// }
//// import dream_postgres/recorder.{
////   type Mode, type Recorder, create_sql_and_parameters_key, intercept, match_on,
////   mode, recorder, start_recorder,
//// }
////
//// /// Starts the recorder of the test that creates an API key. The test
//// /// gives the mode, which it reads from its own config.
//// pub fn start_api_key_recorder(
////   recorder_mode: Mode,
//// ) -> Result(Recorder, Error(PostgresError)) {
////   let ids = create_uuid_normalizer(keep: [])
////   let times = create_timestamp_normalizer(window_days: 400)
////   recorder(file: "test/recordings/api_key_create.json")
////   |> mode(recorder_mode)
////   |> match_on(create_sql_and_parameters_key)
////   |> intercept(fn(request, next) { apply_normalizer(request, ids, next) })
////   |> intercept(fn(request, next) { apply_normalizer(request, times, next) })
////   |> start_recorder
//// }
//// ```
////
//// Attach the started recorder to the config of the app with
//// `config.record`, and start the connection as the app does. In
//// `Record` mode the connection is a live pool, and the recorder saves
//// each request and the answer of PostgreSQL before the answer returns.
//// In `Playback` mode nothing connects: after the interceptors of the
//// config, the recording answers each request. The code under test is the
//// same in both modes, and the recorded cells go through the same codecs
//// and the same checks as live ones.
////
//// Playback follows the recorded order. The key of each request, from
//// `match_on`, must be the key of the next recorded request, else the
//// request fails with `RequestNotMatched`, which names both SQL texts. A
//// request after the last recorded one fails with `RequestNotRecorded`.
////
//// The interceptors of `intercept` change only the copy that the
//// recorder keeps: in `Record` mode what it saves, and in `Playback` mode
//// the request before its key is made. The secrets of the config apply
//// to the copy first. The app always gets the real answer in `Record`
//// mode, and the saved answer in `Playback` mode.

import dream_errors.{type Error}
import dream_postgres/codec.{type Field, field_to_hidden}
import dream_postgres/error.{
  type PostgresError, type Reason, RecorderNotStarted, RecordingInUse,
  RecordingNotFound, RecordingNotWritten,
}
import dream_postgres/interceptor.{
  type Answer, type Interceptor, type Outcome, type Request, CopyFrom,
  CopyFromAnswer, CopyTo, CopyToAnswer, Sql, SqlAnswer, Statement,
  StatementAnswer, copy_rows_to_hidden, hidden_to_copy_rows, row_feed_to_hidden,
}
import dream_postgres/internal/copy/request.{
  type RowFeed, type RowWatcher, RecordedRows, RowWatcher, copy_rows,
}
import dream_postgres/internal/query/definition.{
  type Value, WrittenCell, WrittenSecret, format_codec_name, written,
}
import dream_postgres/internal/recorder/recorder_process.{handle_message}
import dream_postgres/internal/recorder/recorder_state.{
  type Message, type Session, type State, type WriteSeen, AbortedBy, OwnerDown,
  PassingThrough, PlayingBack, Save, Saving, State, Stop, Take, claim,
  handle_recorder_down, start_failure,
}
import dream_postgres/internal/recorder/recording_file.{
  is_file, load_recording, save_recording,
}
import dream_postgres/internal/recorder/replay.{type Replay, Replay}
import dream_postgres/internal/recorder/secrets.{type Secrets}
import dream_postgres/internal/recorder/written_entry.{
  get_every_type, load_all, watched_request, written_request,
}
import dream_postgres/raw.{
  type Cell, type StatementDescription, type TypeDescription, Binary, Null, Text,
}
import dream_postgres/recording.{type RecordedEntry}
import gleam/bit_array.{base16_encode}
import gleam/erlang/process.{
  type Down, type Pid, type Subject, demonitor_process, new_selector,
  new_subject, select, select_map, select_specific_monitor,
  selector_receive_forever, self, send,
}
import gleam/int.{to_string}
import gleam/list.{append, index_map, reverse}
import gleam/option.{None, Some}
import gleam/otp/actor.{
  type Initialised, type Started, new_with_initialiser, on_message, returning,
  selecting, start,
}
import gleam/result.{flatten, map_error, replace, try, unwrap}
import gleam/string.{join}

/// What a recorder does with the requests of its connection.
pub type Mode {
  /// Each request runs on the database, and the recorder saves it and its
  /// answer to the recording file before the answer returns. The file is
  /// new for each run.
  Record
  /// Nothing connects: the recording answers each request. A missing file
  /// fails `start_recorder` with `RecordingNotFound`.
  Playback
  /// `Playback` when the recording file exists, else `Record`.
  RecordMissing
  /// Each request runs on the database, and nothing is saved or read.
  Passthrough
}

/// The settings of a recorder, before it starts.
pub opaque type RecorderBuilder {
  RecorderBuilder(
    path: String,
    mode: Mode,
    key: fn(Request) -> String,
    interceptors: List(Interceptor),
  )
}

/// A started recorder. Attach it to a config with `config.record`.
/// It stops with `pool.stop_pool` of its connection, or when the
/// process that started it ends.
pub opaque type Recorder {
  Recorder(session: Session, subject: Subject(Message), pid: Pid)
}

/// How `pool.start_pool` uses a recorder.
@internal
pub type Attachment {
  /// A pool, with this interceptor after all other interceptors.
  RecordingPool(interceptor: Interceptor)
  /// A pool with no interceptor of the recorder.
  PlainPool
  /// No pool: the replay answers each request. `recorder` is the
  /// recorder to stop with the connection.
  NoPool(replay: Replay, recorder: Recorder)
}

/// A recorder of the recording file at `path`, in `Playback` mode, with
/// the key `create_sql_and_parameters_key` and no interceptor.
///
/// ### Start the recorder of one test <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/start_api_key_recorder.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/normalize.{
///   apply_normalizer, create_timestamp_normalizer, create_uuid_normalizer,
/// }
/// import dream_postgres/recorder.{
///   type Mode, type Recorder, create_sql_and_parameters_key, intercept, match_on,
///   mode, recorder, start_recorder,
/// }
///
/// /// Starts the recorder of the test that creates an API key. The test
/// /// gives the mode, which it reads from its own config.
/// pub fn start_api_key_recorder(
///   recorder_mode: Mode,
/// ) -> Result(Recorder, Error(PostgresError)) {
///   let ids = create_uuid_normalizer(keep: [])
///   let times = create_timestamp_normalizer(window_days: 400)
///   recorder(file: "test/recordings/api_key_create.json")
///   |> mode(recorder_mode)
///   |> match_on(create_sql_and_parameters_key)
///   |> intercept(fn(request, next) { apply_normalizer(request, ids, next) })
///   |> intercept(fn(request, next) { apply_normalizer(request, times, next) })
///   |> start_recorder
/// }
/// ```
pub fn recorder(file path: String) -> RecorderBuilder {
  RecorderBuilder(
    path:,
    mode: Playback,
    key: create_sql_and_parameters_key,
    interceptors: [],
  )
}

/// Sets the mode.
///
/// ### Start the recorder of one test <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/start_api_key_recorder.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/normalize.{
///   apply_normalizer, create_timestamp_normalizer, create_uuid_normalizer,
/// }
/// import dream_postgres/recorder.{
///   type Mode, type Recorder, create_sql_and_parameters_key, intercept, match_on,
///   mode, recorder, start_recorder,
/// }
///
/// /// Starts the recorder of the test that creates an API key. The test
/// /// gives the mode, which it reads from its own config.
/// pub fn start_api_key_recorder(
///   recorder_mode: Mode,
/// ) -> Result(Recorder, Error(PostgresError)) {
///   let ids = create_uuid_normalizer(keep: [])
///   let times = create_timestamp_normalizer(window_days: 400)
///   recorder(file: "test/recordings/api_key_create.json")
///   |> mode(recorder_mode)
///   |> match_on(create_sql_and_parameters_key)
///   |> intercept(fn(request, next) { apply_normalizer(request, ids, next) })
///   |> intercept(fn(request, next) { apply_normalizer(request, times, next) })
///   |> start_recorder
/// }
/// ```
pub fn mode(builder: RecorderBuilder, mode: Mode) -> RecorderBuilder {
  RecorderBuilder(..builder, mode:)
}

/// Sets the key of each request: `create_sql_and_parameters_key`,
/// `match.create_sql_key`, or a function of the app. The recorder saves the key
/// with each request, and playback compares the key of each request with
/// the key of the next recorded request.
///
/// ### Match on the SQL only <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/start_sql_only_recorder.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/recorder.{
///   type Mode, type Recorder, create_sql_key, match_on, mode, recorder,
///   start_recorder,
/// }
///
/// /// A recorder that takes any parameters of the recorded SQL, for a test
/// /// whose parameters change in each run.
/// pub fn start_sql_only_recorder(
///   recorder_mode: Mode,
/// ) -> Result(Recorder, Error(PostgresError)) {
///   recorder(file: "test/recordings/api_key_list.json")
///   |> mode(recorder_mode)
///   |> match_on(create_sql_key)
///   |> start_recorder
/// }
/// ```
pub fn match_on(
  builder: RecorderBuilder,
  key: fn(Request) -> String,
) -> RecorderBuilder {
  RecorderBuilder(..builder, key:)
}

/// Adds an interceptor that runs only on the copy that the recorder
/// keeps, after the interceptors added before. In `Record` mode it
/// changes what is saved: the request and the answer. In `Playback` mode
/// it changes the request before its key is made, and the app gets the
/// saved answer. See `dream_postgres/normalize`.
///
/// ### Start the recorder of one test <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/start_api_key_recorder.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/normalize.{
///   apply_normalizer, create_timestamp_normalizer, create_uuid_normalizer,
/// }
/// import dream_postgres/recorder.{
///   type Mode, type Recorder, create_sql_and_parameters_key, intercept, match_on,
///   mode, recorder, start_recorder,
/// }
///
/// /// Starts the recorder of the test that creates an API key. The test
/// /// gives the mode, which it reads from its own config.
/// pub fn start_api_key_recorder(
///   recorder_mode: Mode,
/// ) -> Result(Recorder, Error(PostgresError)) {
///   let ids = create_uuid_normalizer(keep: [])
///   let times = create_timestamp_normalizer(window_days: 400)
///   recorder(file: "test/recordings/api_key_create.json")
///   |> mode(recorder_mode)
///   |> match_on(create_sql_and_parameters_key)
///   |> intercept(fn(request, next) { apply_normalizer(request, ids, next) })
///   |> intercept(fn(request, next) { apply_normalizer(request, times, next) })
///   |> start_recorder
/// }
/// ```
pub fn intercept(
  builder: RecorderBuilder,
  added_interceptor: Interceptor,
) -> RecorderBuilder {
  RecorderBuilder(
    ..builder,
    interceptors: append(builder.interceptors, [added_interceptor]),
  )
}

/// Starts the recorder, in a process that ends with the process that
/// starts it. In `Record` mode it writes an empty recording first, and
/// makes each missing directory of the path. In `Playback` mode it reads
/// the recording. A path that another recorder that runs holds fails with
/// `RecordingInUse`.
///
/// ### Start the recorder of one test <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/start_api_key_recorder.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/normalize.{
///   apply_normalizer, create_timestamp_normalizer, create_uuid_normalizer,
/// }
/// import dream_postgres/recorder.{
///   type Mode, type Recorder, create_sql_and_parameters_key, intercept, match_on,
///   mode, recorder, start_recorder,
/// }
///
/// /// Starts the recorder of the test that creates an API key. The test
/// /// gives the mode, which it reads from its own config.
/// pub fn start_api_key_recorder(
///   recorder_mode: Mode,
/// ) -> Result(Recorder, Error(PostgresError)) {
///   let ids = create_uuid_normalizer(keep: [])
///   let times = create_timestamp_normalizer(window_days: 400)
///   recorder(file: "test/recordings/api_key_create.json")
///   |> mode(recorder_mode)
///   |> match_on(create_sql_and_parameters_key)
///   |> intercept(fn(request, next) { apply_normalizer(request, ids, next) })
///   |> intercept(fn(request, next) { apply_normalizer(request, times, next) })
///   |> start_recorder
/// }
/// ```
pub fn start_recorder(
  builder: RecorderBuilder,
) -> Result(Recorder, Error(PostgresError)) {
  let owner = self()
  new_with_initialiser(5000, start_session(_, builder, owner))
  |> on_message(handle_message)
  |> start
  |> map_error(RecorderNotStarted)
  |> try(get_started_recorder)
  |> map_error(start_failure)
}

/// How `pool.start_pool` uses the recorder, with the secrets of the
/// config it is attached to.
@internal
pub fn attachment(active_recorder: Recorder, secrets: Secrets) -> Attachment {
  case active_recorder.session {
    Saving ->
      RecordingPool(fn(request, next) {
        record(active_recorder, secrets, request, next)
      })
    PlayingBack ->
      NoPool(
        Replay(
          answer: load_request(_, active_recorder, secrets),
          aborted_by: fn() { ask(active_recorder, AbortedBy) },
        ),
        recorder: active_recorder,
      )
    PassingThrough -> PlainPool
  }
}

/// Stops the recorder. A request after it fails with `RecorderStopped`.
/// `pool.stop_pool` of its connection calls it.
@internal
pub fn stop(active_recorder: Recorder) -> Nil {
  let monitor = process.monitor(active_recorder.pid)
  send(active_recorder.subject, Stop)
  new_selector()
  |> select_specific_monitor(monitor, ignore_down)
  |> selector_receive_forever
}

// --- Request keys ----------------------------------------------------------------
//
// The keys of `match_on`: what a recorder makes of each request to check,
// in playback, that it is the next request of the recording. A recorder
// makes the key after its own interceptors, so a key holds the
// placeholders of `dream_postgres/normalize`, not the random values.

/// The key of the kind, the SQL, and each written parameter or row of the
/// request. A secret parameter counts only by its position and its codec,
/// so any value of the same codec matches it. The default of a recorder.
///
/// ### Start the recorder of one test <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/start_api_key_recorder.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/normalize.{
///   apply_normalizer, create_timestamp_normalizer, create_uuid_normalizer,
/// }
/// import dream_postgres/recorder.{
///   type Mode, type Recorder, create_sql_and_parameters_key, intercept, match_on,
///   mode, recorder, start_recorder,
/// }
///
/// /// Starts the recorder of the test that creates an API key. The test
/// /// gives the mode, which it reads from its own config.
/// pub fn start_api_key_recorder(
///   recorder_mode: Mode,
/// ) -> Result(Recorder, Error(PostgresError)) {
///   let ids = create_uuid_normalizer(keep: [])
///   let times = create_timestamp_normalizer(window_days: 400)
///   recorder(file: "test/recordings/api_key_create.json")
///   |> mode(recorder_mode)
///   |> match_on(create_sql_and_parameters_key)
///   |> intercept(fn(request, next) { apply_normalizer(request, ids, next) })
///   |> intercept(fn(request, next) { apply_normalizer(request, times, next) })
///   |> start_recorder
/// }
/// ```
pub fn create_sql_and_parameters_key(request: Request) -> String {
  let parameter_lines = index_map(request.parameters, format_parameter)
  let row_lines = case request.kind {
    CopyFrom(rows:, ..) ->
      run_row_feed(row_feed_to_hidden(rows), [])
      |> index_map(format_row)
    Statement | Sql | CopyTo -> []
  }
  join([create_sql_key(request), ..append(parameter_lines, row_lines)], "\n")
}

/// The key of the kind and the SQL of the request: the parameters and the
/// rows do not count.
///
/// ### Match on the SQL only <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/start_sql_only_recorder.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/recorder.{
///   type Mode, type Recorder, create_sql_key, match_on, mode, recorder,
///   start_recorder,
/// }
///
/// /// A recorder that takes any parameters of the recorded SQL, for a test
/// /// whose parameters change in each run.
/// pub fn start_sql_only_recorder(
///   recorder_mode: Mode,
/// ) -> Result(Recorder, Error(PostgresError)) {
///   recorder(file: "test/recordings/api_key_list.json")
///   |> mode(recorder_mode)
///   |> match_on(create_sql_key)
///   |> start_recorder
/// }
/// ```
pub fn create_sql_key(request: Request) -> String {
  format_kind_name(request) <> "\n" <> request.sql
}

fn get_started_recorder(
  started: Started(#(Subject(Message), Result(Session, Reason))),
) -> Result(Recorder, Reason) {
  let #(subject, loaded) = started.data
  let new_recorder =
    Recorder(session: PassingThrough, subject:, pid: started.pid)
  case loaded {
    Ok(session) -> Ok(Recorder(..new_recorder, session:))
    Error(reason) -> {
      stop(new_recorder)
      Error(reason)
    }
  }
}

fn format_kind_name(request: Request) -> String {
  case request.kind {
    Statement -> "statement"
    Sql -> "sql"
    CopyFrom(..) -> "copy_from"
    CopyTo -> "copy_to"
  }
}

fn format_field_text(field: Field) -> String {
  field
  |> field_to_hidden
  |> format_parameter_text
}

fn format_parameter_text(parameter: Value) -> String {
  case written(parameter) {
    Some(WrittenCell(type_description:, cell:)) ->
      type_description.name <> " " <> format_cell_text(cell)
    Some(WrittenSecret(..)) -> "secret " <> format_codec_name(parameter)
    None -> "not written " <> format_codec_name(parameter)
  }
}

fn format_cell_text(cell: Cell) -> String {
  case cell {
    Binary(bytes:) -> "binary " <> base16_encode(bytes)
    Text(bytes:) -> "text " <> base16_encode(bytes)
    Null -> "null"
  }
}

fn run_row_feed(rows: RowFeed, read: List(List(Value))) -> List(List(Value)) {
  case request.get_next_row(rows) {
    Some(#(values, rest)) -> run_row_feed(rest, [values, ..read])
    None -> reverse(read)
  }
}

// --- The process --------------------------------------------------------------------

fn initialised(
  builder: RecorderBuilder,
  owner: Pid,
  subject: Subject(Message),
) -> Initialised(State, Message, #(Subject(Message), Result(Session, Reason))) {
  let owner_monitor = process.monitor(owner)
  let loaded = load(builder)
  actor.initialised(State(
    path: builder.path,
    key: builder.key,
    interceptors: builder.interceptors,
    saved: [],
    waiting: result.map(loaded, get_session_entries)
      |> unwrap([]),
    aborted_by: None,
  ))
  |> selecting(
    new_selector()
    |> select(subject)
    |> select_specific_monitor(owner_monitor, create_owner_down),
  )
  |> returning(#(subject, result.map(loaded, get_session_mode)))
}

// Takes the path for this process, then makes the file or reads it.
fn load(
  builder: RecorderBuilder,
) -> Result(#(Session, List(RecordedEntry)), Reason) {
  let path = builder.path
  use Nil <- try(case claim(path) {
    True -> Ok(Nil)
    False -> Error(RecordingInUse(path:))
  })
  load_by_mode(builder, path)
}

// Sends a message to the recorder and waits for its answer. A recorder
// that is stopped gives `RecorderStopped`.
fn ask(
  active_recorder: Recorder,
  make: fn(Subject(answer)) -> Message,
) -> Result(answer, Reason) {
  let reply_to = new_subject()
  let monitor = process.monitor(active_recorder.pid)
  send(active_recorder.subject, make(reply_to))
  let answer =
    new_selector()
    |> select_map(reply_to, Ok)
    |> select_specific_monitor(monitor, handle_recorder_down)
    |> selector_receive_forever
  demonitor_process(monitor)
  answer
}

// --- The file -----------------------------------------------------------------------

// --- Record -------------------------------------------------------------------------

// Passes the request on with each parameter or row field watched, so the
// recorder sees each cell as it was written and its type, then saves the
// copy of the request with the answer. The app gets the answer of the
// database.
fn record(
  active_recorder: Recorder,
  secrets: Secrets,
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  let seen = new_subject()
  let outcome = next(watched_request(request, seen))
  let events = load_all(seen, [])
  let copy = written_request(request, events)
  record_outcome(outcome, active_recorder, secrets, copy, events)
}

fn save(
  active_recorder: Recorder,
  secrets: Secrets,
  copy: Request,
  outcome: Outcome,
  types: List(TypeDescription),
) -> Outcome {
  ask(active_recorder, Save(copy, outcome, types, secrets, _))
  |> flatten
  |> try(get_saved_outcome(_, outcome))
}

// Sees each row of a `run_copy_to`, and saves the stream when it ends.
fn stream_watcher(
  active_recorder: Recorder,
  secrets: Secrets,
  copy: Request,
  description: StatementDescription(String),
  types: List(TypeDescription),
  rows: List(List(Cell)),
) -> RowWatcher {
  RowWatcher(
    take: fn(cells) {
      stream_watcher(active_recorder, secrets, copy, description, types, [
        cells,
        ..rows
      ])
    },
    finish: save_stream(
      _,
      rows,
      active_recorder,
      secrets,
      copy,
      types,
      description,
    ),
  )
}

// --- Saving -------------------------------------------------------------------------

// --- Playback -----------------------------------------------------------------------

fn start_session(subject, builder, owner) {
  Ok(initialised(builder, owner, subject))
}

fn load_request(request, active_recorder, secrets) {
  ask(active_recorder, Take(request, secrets, _)) |> flatten
}

fn ignore_down(_down: Down) {
  Nil
}

fn format_parameter(parameter, position) {
  "$" <> to_string(position + 1) <> " " <> format_field_text(parameter)
}

fn format_row(row, number) {
  "row "
  <> to_string(number + 1)
  <> " "
  <> join(list.map(row, format_parameter_text), ", ")
}

fn get_session_entries(session: #(Session, List(RecordedEntry))) {
  session.1
}

fn create_owner_down(_down: Down) {
  OwnerDown
}

fn get_session_mode(session: #(Session, List(RecordedEntry))) {
  session.0
}

fn create_playback(entries) {
  #(PlayingBack, entries)
}

fn get_saved_outcome(_saved, outcome) {
  outcome
}

fn save_stream(
  ending,
  rows,
  active_recorder,
  secrets,
  copy,
  types,
  description,
) {
  let outcome =
    Ok(CopyToAnswer(
      description:,
      types:,
      rows: hidden_to_copy_rows(
        copy_rows(RecordedRows(rows: reverse(rows), ending:), []),
      ),
    ))
  save(active_recorder, secrets, copy, outcome, get_every_type([], types))
  |> replace(Nil)
}

fn load_by_mode(builder: RecorderBuilder, path: String) {
  case builder.mode, is_file(path) {
    Record, _ | RecordMissing, False ->
      save_recording(path, [])
      |> replace(#(Saving, []))
      |> map_error(RecordingNotWritten(path, _))
    Playback, True | RecordMissing, True ->
      load_recording(path)
      |> result.map(create_playback)
    Playback, False -> Error(RecordingNotFound(path:))
    Passthrough, _ -> Ok(#(PassingThrough, []))
  }
}

fn record_outcome(
  outcome: Result(Answer, Reason),
  active_recorder: Recorder,
  secrets: Secrets,
  copy: Request,
  events: List(WriteSeen),
) {
  case outcome {
    Ok(CopyToAnswer(description:, types:, rows:)) ->
      Ok(CopyToAnswer(
        description:,
        types:,
        rows: request.watch(
          copy_rows_to_hidden(rows),
          stream_watcher(active_recorder, secrets, copy, description, types, []),
        )
          |> hidden_to_copy_rows,
      ))
    Ok(StatementAnswer(types:, ..)) ->
      save(
        active_recorder,
        secrets,
        copy,
        outcome,
        get_every_type(events, types),
      )
    Ok(SqlAnswer(..)) | Ok(CopyFromAnswer(..)) | Error(_) ->
      save(active_recorder, secrets, copy, outcome, get_every_type(events, []))
  }
}
