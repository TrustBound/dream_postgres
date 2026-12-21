//// Script PostgreSQL replies and capture a public interceptor's answers on
//// an authenticated session. The initial warm-up occupies cache slot one.

import dream_errors.{type Error, get_cause}
import dream_postgres/codec.{custom, int, nullable, text}
import dream_postgres/config.{CacheStatements, NoStatementCache, notices}
import dream_postgres/error.{type PostgresError, get_sql_state}
import dream_postgres/interceptor.{SqlAnswer, StatementAnswer}
import dream_postgres/pool.{add_connection_interceptor, run_with_connection}
import dream_postgres/query.{affected, all, parameter, query, run_sql}
import dream_postgres/raw.{ParameterDescription, StatementDescription}
import dream_postgres/row.{column, row, single}
import dream_postgres/sql_state.{FeatureNotSupported}
import driver/proxy.{CheckFrames, Execute, Portal, Prepare, Simple, SplitPrepare}
import fixtures/column_description.{new}
import fixtures/protocol_peer.{frame}
import fixtures/query_peer.{
  describe_statement, encode_description, run_configured, run_script,
  run_with_cache,
}
import gleam/erlang/process.{new_subject, receive, send}
import gleam/function.{identity}
import gleam/option.{None, Some}
import gleam/result.{flatten, map_error, replace_error, try}
import gleam/string.{inspect}

const ready = <<"Z", 5:32, "I">>

const slot = "dream_postgres_2"

const end_batch = <<"E", 9:32, 0, 0:32, "S", 4:32>>

const sql = "SELECT $1::int4"

/// One int4 column in text or binary format.
pub fn column_header(name, format) {
  frame(84, <<
    1:16,
    name:utf8,
    0,
    16_384:32,
    1:16,
    23:32,
    4:16,
    -1:32,
    format:16,
  >>)
}

/// A duplicate detected while handling the query.
pub fn unique_failure() {
  frame(69, <<
    "SERROR",
    0,
    "VERROR",
    0,
    "C23505",
    0,
    "Mduplicate key value violates unique constraint",
    0,
    0,
  >>)
}

/// CommandComplete for a tag, including the empty tag.
pub fn command(tag) {
  frame(67, <<tag:utf8, 0>>)
}

/// Force two explicit result formats and send one more cell than requested.
pub fn read_excess_cells(bytes) {
  let fields = StatementDescription([], [new("id", 23), new("name", 25)])
  let script = [describe_statement(fields), Execute(bytes)]
  use outcome <- try(
    run_script(script, all(query("SELECT id, name FROM people"), pair(), _)),
  )
  case outcome {
    Error(error) -> Ok(get_cause(error).reason)
    Ok(rows) -> Error("Expected a row format failure, got " <> inspect(rows))
  }
}

/// Inspect both the raw command result and the application return value.
pub fn read_tag(tag) {
  let steps = [
    describe_statement(empty()),
    Execute(<<"2", 4:32, { command(tag) }:bits, ready:bits>>),
  ]
  read_command(steps)
}

/// A response to an empty prepared query still carries an empty command.
pub fn read_empty() {
  read_command([
    describe_statement(empty()),
    Execute(<<"2", 4:32, "I", 4:32, ready:bits>>),
  ])
}

/// The query and its parameters may be described separately from execution.
pub fn read_description() {
  let types = <<2:16, 23:32, 25:32>>
  let reply = <<
    "1",
    4:32,
    { frame(116, types) }:bits,
    { pair_description(0) }:bits,
    ready:bits,
  >>
  let steps = [
    Prepare(reply),
    Execute(<<"2", 4:32, { command("SELECT 0") }:bits, ready:bits>>),
  ]
  let request =
    query("SELECT id, name FROM users WHERE id=$1 AND name=$2")
    |> parameter(int, 1)
    |> parameter(text, "ada")
  use #(#(fields, _result), _count) <- try(
    read_response(steps, affected(request, _)),
  )
  Ok(fields)
}

/// Demand Close, Parse, Describe and Sync in one batch after cache eviction.
pub fn read_eviction() {
  let close = frame(67, <<"S", "dream_postgres_1", 0>>)
  let prepare = prepare_bytes("DELETE FROM jobs")
  let response = <<"3", 4:32, { encode_description(empty()) }:bits>>
  let steps = [
    CheckFrames(<<close:bits, prepare:bits>>, response),
    Execute(completed()),
  ]
  run_with_cache(CacheStatements(1), steps, affected(
    query("DELETE FROM jobs"),
    _,
  ))
  |> map_inner
}

/// A failed run inside a transaction leaves a deferred Close. Two
/// invalidations must be retired in order before the subsequent Parse.
pub fn read_stale_statements() {
  let close_a = frame(67, <<"S", "dream_postgres_2", 0>>)
  let close_b = frame(67, <<"S", "dream_postgres_3", 0>>)
  let prepare = prepare_at("dream_postgres_4", "DELETE FROM jobs")
  let expected = <<close_a:bits, close_b:bits, prepare:bits>>
  let response = <<"3", 4:32, "3", 4:32, { encode_description(empty()) }:bits>>
  let begin = Simple(<<{ command("BEGIN") }:bits, "Z", 5:32, "T">>)
  let rollback = Simple(<<{ command("ROLLBACK") }:bits, ready:bits>>)
  let failure =
    frame(69, <<
      "SERROR",
      0,
      "VERROR",
      0,
      "C0A000",
      0,
      "Mcached plan must not change result type",
      0,
      0,
    >>)
  let stale = Execute(<<failure:bits, "Z", 5:32, "E">>)
  let prepare_empty = describe_statement(empty())
  let steps = [
    prepare_empty,
    Execute(completed()),
    prepare_empty,
    Execute(completed()),
    begin,
    stale,
    rollback,
    begin,
    stale,
    rollback,
    CheckFrames(expected, response),
    Execute(completed()),
  ]
  use result <- try(run_script(steps, run_with_connection(_, run: evict_both)))
  result |> map_error(inspect) |> flatten
}

/// Verify a Parse with a parameter followed by a statement Describe.
pub fn read_named_prepare() {
  let fields = StatementDescription([ParameterDescription(23)], [])
  let steps = [
    CheckFrames(prepare_bytes(sql), encode_description(fields)),
    Execute(completed()),
  ]
  let request = query(sql) |> parameter(int, 7)
  use #(#(description, _rows), _count) <- try(
    read_response(steps, affected(request, _)),
  )
  Ok(description)
}

/// Verify that a parameter-free Bind has exactly three empty lists.
pub fn read_empty_bind() {
  let statement = "DELETE FROM jobs"
  let bind = frame(66, <<0, slot:utf8, 0, 0:16, 0:16, 0:16>>)
  let steps = [
    CheckFrames(prepare_bytes(statement), encode_description(empty())),
    CheckFrames(<<bind:bits, end_batch:bits>>, completed()),
  ]
  run_script(steps, affected(query(statement), _)) |> map_inner
}

/// A completed command with no parameters or result columns.
pub fn read_no_data() {
  let steps = [describe_statement(empty()), Execute(completed())]
  use #(#(fields, _rows), _count) <- try(
    read_response(steps, affected(query("DELETE FROM jobs"), _)),
  )
  Ok(fields)
}

/// Pause the server after ParseComplete, checking that the client waits for
/// the remaining fields without sending an extra frontend message.
pub fn read_paused(parsed) {
  let reply = <<"t", 6:32, 0:16, "n", 4:32, ready:bits>>
  let split = case parsed {
    True -> SplitPrepare(<<"1", 4:32>>, reply)
    False -> SplitPrepare(<<"1", 4:32, "t", 6:32, 0:16, "n", 4:32>>, ready)
  }
  let steps = [split, Execute(completed())]
  read_command(steps)
}

/// Verify the exact named Prepare and mixed-format Bind, including a null.
pub fn read_mixed_parameters() {
  let statement = "SELECT $1::int4, $2::text, $3::int4"
  let fields =
    StatementDescription(
      [
        ParameterDescription(23),
        ParameterDescription(25),
        ParameterDescription(23),
      ],
      [],
    )
  let expected =
    frame(66, <<
      0,
      slot:utf8,
      0,
      3:16,
      1:16,
      0:16,
      0:16,
      3:16,
      4:32,
      7:32,
      1:32,
      "a",
      -1:32,
      0:16,
    >>)
  let steps = [
    CheckFrames(prepare_bytes(statement), encode_description(fields)),
    CheckFrames(<<expected:bits, end_batch:bits>>, completed()),
  ]
  let request =
    query(statement)
    |> parameter(int, 7)
    |> parameter(text_codec(), "a")
    |> parameter(nullable(int), None)
  read_response(steps, affected(request, _))
}

/// A client without a statement cache sends the unnamed five-message batch.
pub fn read_unnamed() {
  let fields = StatementDescription([ParameterDescription(23)], [new("n", 23)])
  let parse = frame(80, <<0, sql:utf8, 0, 0:16>>)
  let bind = frame(66, <<0, 0, 1:16, 1:16, 1:16, 4:32, 5:32, 1:16, 1:16>>)
  let expected = <<parse:bits, bind:bits, "D", 6:32, "P", 0, end_batch:bits>>
  let reply = <<
    "1",
    4:32,
    "2",
    4:32,
    { column_header("n", 1) }:bits,
    "D",
    14:32,
    1:16,
    4:32,
    5:32,
    { command("SELECT 1") }:bits,
    ready:bits,
  >>
  let steps = [describe_statement(fields), CheckFrames(expected, reply)]
  let request = query(sql) |> parameter(int, 5)
  run_with_cache(NoStatementCache, steps, all(request, single(int), _))
  |> map_inner
}

/// Exercise both cached and unnamed portals with mixed binary and text cells.
pub fn read_pairs(cached) {
  let fields = StatementDescription([], [new("id", 23), new("name", 25)])
  let rows = <<
    "D",
    21:32,
    2:16,
    4:32,
    1:32,
    3:32,
    "ada",
    "D",
    18:32,
    2:16,
    4:32,
    2:32,
    -1:32,
    { command("SELECT 2") }:bits,
    ready:bits,
  >>
  let #(cache, exchange) = case cached {
    True -> #(CacheStatements(32), Execute(<<"2", 4:32, rows:bits>>))
    False -> #(
      NoStatementCache,
      Portal(<<"1", 4:32, "2", 4:32, { pair_description(1) }:bits, rows:bits>>),
    )
  }
  let run = all(query("SELECT id, name FROM users"), pair(), _)
  use response <- try(
    run_with_cache(
      cache,
      [describe_statement(fields), exchange],
      observe_statement(run, _),
    ),
  )
  use #(#(_fields, raw), values) <- try(response)
  Ok(#(raw, values))
}

/// Commands without a row reader request text from PostgreSQL.
pub fn read_text_rows() {
  let fields = StatementDescription([], [new("id", 23), new("name", 25)])
  let reply = <<
    "2",
    4:32,
    "D",
    18:32,
    2:16,
    1:32,
    "1",
    3:32,
    "ada",
    { command("SELECT 1") }:bits,
    ready:bits,
  >>
  read_command([describe_statement(fields), Execute(reply)])
}

/// A single requested binary format also applies to later fields of a row.
pub fn read_repeated_format() {
  let fields = StatementDescription([], [new("id", 23)])
  let reply = <<
    "2",
    4:32,
    "D",
    22:32,
    2:16,
    4:32,
    1:32,
    4:32,
    2:32,
    { command("SELECT 1") }:bits,
    ready:bits,
  >>
  let steps = [describe_statement(fields), Execute(reply)]
  let run = all(query("SELECT id"), single(int), _)
  use result <- try(run_script(steps, read_raw_result(run, _)))
  result
}

/// NoData in an unnamed portal gives a command result with no rows.
pub fn read_unnamed_command() {
  let response = <<
    "1",
    4:32,
    "2",
    4:32,
    "n",
    4:32,
    { command("DELETE 1") }:bits,
    ready:bits,
  >>
  let steps = [describe_statement(empty()), Portal(response)]
  run_with_cache(NoStatementCache, steps, affected(query("DELETE FROM jobs"), _))
  |> map_inner
}

/// Capture every statement result of a public simple query.
pub fn read_simple(sql_text, response) {
  let request = frame(81, <<sql_text:utf8, 0>>)
  let steps = [CheckFrames(request, response)]
  run_script(steps, observe_sql(sql_text, _)) |> flatten
}

/// Interleave asynchronous replies with a statement or server refusal.
pub fn read_messages(after_error) {
  let events = new_subject()
  let setting = frame(83, <<"TimeZone", 0, "UTC", 0>>)
  let notice =
    frame(78, <<
      "SNOTICE",
      0,
      "VNOTICE",
      0,
      "C00000",
      0,
      "Mtable t does not exist, skipping",
      0,
      0,
    >>)
  let job = frame(65, <<42:32, "jobs", 0, "start", 0>>)
  let status = frame(83, <<"is_superuser", 0, "off", 0>>)
  let steps = case after_error {
    False -> [
      Prepare(<<
        setting:bits,
        "1",
        4:32,
        notice:bits,
        "t",
        6:32,
        0:16,
        job:bits,
        "n",
        4:32,
        status:bits,
        ready:bits,
      >>),
      Execute(completed()),
    ]
    True -> [
      Prepare(<<
        { unique_failure() }:bits,
        setting:bits,
        notice:bits,
        ready:bits,
      >>),
    ]
  }
  use result <- try(
    run_configured(notices(_, events), steps, affected(
      query("DELETE FROM jobs"),
      _,
    )),
  )
  use event <- try(
    receive(events, 500) |> replace_error("Missing server notice"),
  )
  Ok(#(event.message, map_error(result, reason)))
}

/// Collect simple query results through the public interceptor.
pub fn observe_sql(sql_text, pool) {
  let events = new_subject()
  use Nil <- try(run_sql(sql_text, watch(events, pool)) |> map_error(inspect))
  use answer <- try(
    receive(events, 0) |> replace_error("Expected an SQL result"),
  )
  case answer {
    SqlAnswer(results) -> Ok(results)
    other -> Error("Expected simple SQL, got " <> inspect(other))
  }
}

/// Observe a successful extended query through the public interceptor.
pub fn observe_statement(run, pool) {
  let events = new_subject()
  use value <- try(run(watch(events, pool)) |> map_error(inspect))
  use result <- try(read_answer(events))
  Ok(#(result, value))
}

fn map_inner(response) {
  use result <- try(response)
  map_error(result, inspect)
}

fn prepare_bytes(statement) {
  prepare_at(slot, statement)
}

fn evict_both(held) {
  let first = query("DELETE FROM a")
  let second = query("DELETE FROM b")
  use _a <- try(affected(first, held) |> map_error(inspect))
  use _b <- try(affected(second, held) |> map_error(inspect))
  use Nil <- try(invalidate(first, held))
  use Nil <- try(invalidate(second, held))
  affected(query("DELETE FROM jobs"), held) |> map_error(inspect)
}

fn invalidate(request, held) {
  use Nil <- try(run_sql("BEGIN", held) |> map_error(inspect))
  let outcome = affected(request, held)
  use Nil <- try(run_sql("ROLLBACK", held) |> map_error(inspect))
  case outcome {
    Ok(value) -> Error("A stale statement returned " <> inspect(value))
    Error(error) -> check_stale(error)
  }
}

fn check_stale(error) {
  case get_sql_state(error) {
    Some(FeatureNotSupported) -> Ok(Nil)
    _ -> Error("Expected SQLSTATE 0A000, got " <> inspect(error))
  }
}

fn prepare_at(name, statement) {
  let parse = frame(80, <<name:utf8, 0, statement:utf8, 0, 0:16>>)
  let describe = frame(68, <<"S", name:utf8, 0>>)
  <<parse:bits, describe:bits, "S", 4:32>>
}

fn pair_description(first) {
  frame(84, <<
    2:16,
    "id",
    0,
    16_384:32,
    1:16,
    23:32,
    4:16,
    -1:32,
    first:16,
    "name",
    0,
    16_384:32,
    2:16,
    25:32,
    -1:16,
    -1:32,
    0:16,
  >>)
}

fn completed() {
  <<"2", 4:32, { command("DELETE 1") }:bits, ready:bits>>
}

fn empty() {
  StatementDescription([], [])
}

fn text_codec() {
  custom(type_name: "text", to_text: identity, from_text: Ok, placeholder: "")
}

fn pair() {
  use id <- column(int)
  use name <- column(nullable(text_codec()))
  row(#(id, name))
}

fn watch(events, pool) {
  add_connection_interceptor(pool, using: fn(request, next) {
    record(events, next(request))
  })
}

fn record(events, result) {
  case result {
    Ok(answer) -> send(events, answer)
    Error(_) -> Nil
  }
  result
}

fn read_response(steps, run) {
  run_script(steps, observe_statement(run, _)) |> flatten
}

fn read_raw_result(run, pool) {
  let events = new_subject()
  let result = run(watch(events, pool))
  case read_answer(events) {
    Ok(#(_description, rows)) -> Ok(#(rows, map_error(result, reason)))
    Error(problem) -> Error(problem <> " from " <> inspect(result))
  }
}

fn read_answer(events) {
  use answer <- try(
    receive(events, 0) |> replace_error("Expected a statement answer"),
  )
  case answer {
    StatementAnswer(description:, result:, ..) -> Ok(#(description, result))
    other -> Error("Unexpected statement answer " <> inspect(other))
  }
}

fn read_command(steps) {
  use #(#(_description, rows), count) <- try(
    read_response(steps, affected(query("DELETE FROM jobs"), _)),
  )
  Ok(#(rows, count))
}

fn reason(failure: Error(PostgresError)) {
  get_cause(failure).reason
}
