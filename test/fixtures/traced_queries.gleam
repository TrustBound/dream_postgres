//// Observe spans in the process issuing the public query. Record the
//// operation after setup, and verify the expected number of prepare and
//// execution spans before inspecting the last one.

import dream_errors.{get_cause}
import dream_postgres/boot_check.{command_check, query_check, validate_queries}
import dream_postgres/codec.{field, int, text}
import dream_postgres/config.{
  TlsOff, database, default_config, host, port, set_pool_size, tls, user,
}
import dream_postgres/copy.{run_copy_from, run_copy_to}
import dream_postgres/error.{
  ParameterCountMismatch, RequestNotWritable, Server, ServerError,
  ZeroByteInString,
}
import dream_postgres/pool.{start_pool, stop_pool}
import dream_postgres/query.{affected, named, one, parameter, query, run_sql}
import dream_postgres/row.{single}
import dream_postgres/sql_state.{RaiseException, UndefinedTable}
import dream_postgres/table.{table}
import driver/proxy.{type Exchange, Prepare, Simple}
import driver/servers.{first_driver_server}
import driver/test_tracer.{record_spans_here, spans_now}
import fixtures/live_query.{run_session}
import fixtures/notice_bytes.{warning_notice_bytes}
import fixtures/query_peer.{run_script}
import gleam/bit_array.{concat}
import gleam/list.{last, length}
import gleam/result.{flatten, map_error, replace_error, try}
import gleam/string.{inspect}

const warning_function_sql =
  "CREATE OR REPLACE FUNCTION pg_temp.warn() RETURNS int LANGUAGE plpgsql AS $$BEGIN RAISE WARNING 'copied'; RETURN 1; END$$"

/// Run one named or unnamed SELECT with an actual text parameter.
pub fn read_parameter(name, value) {
  let command = query("SELECT $1::text") |> parameter(text, value)
  let prepared = case name {
    "" -> command
    label -> named(command, label)
  }
  trace(one(prepared, single(text), _), 2)
}

/// Capture the successful execution as well as the prepare.
pub fn read_command(sql) {
  trace(affected(query(sql), _), 2)
}

/// Simple queries issue one span regardless of the number of statements.
pub fn read_simple(sql) {
  trace(run_sql(sql, _), 1)
}

/// Capture the failure of the initial prepare.
pub fn read_refused(sql) {
  run_session(first_driver_server.port, refused(sql, _))
}

/// The server returns a warning in the initial statement description.
pub fn read_prepare_warning() {
  let bytes =
    concat([
      warning_notice_bytes("01000", "while preparing"),
      <<"1":utf8, 4:32, "t":utf8, 6:32, 0:16, "n":utf8, 4:32>>,
      <<"Z":utf8, 5:32, "I":utf8>>,
    ])
  run_script([Prepare(bytes)], prepare_warning) |> flatten
}

/// Capture the prepare of an actual SELECT without executing it.
pub fn read_prepared() {
  trace(
    validate_queries(
      [
        [
          query_check(
            query("SELECT $1::int") |> parameter(int, 12),
            single(int),
          ),
        ],
      ],
      _,
    ),
    1,
  )
}

/// Verify a subsequent query after a failing statement.
pub fn read_following(sql) {
  run_session(first_driver_server.port, after_failure(sql, _))
}

/// Count entries for one SQL text under two names.
pub fn count_entries() {
  run_session(first_driver_server.port, read_count)
}

/// COPY TO with a server warning on the same connection.
pub fn read_export(with_following) {
  run_session(first_driver_server.port, export_warning(with_following, _))
}

/// COPY TO of one integer.
pub fn read_copy() {
  trace(export_row("SELECT 1", _), 2)
}

/// Return an invalid row from the application's writer callback.
pub fn read_failed_copy() {
  run_session(first_driver_server.port, write_invalid)
}

/// Read a real span on a loopback peer whose login needs no password.
pub fn read_target(default_port) {
  let start = case default_port {
    True -> start_default_recording
    False -> start_recording
  }
  let ready = <<"R", 8:32, 0:32, "Z", 5:32, "I">>
  let reply = <<
    "C",
    13:32,
    "SELECT 1",
    0,
    "C",
    13:32,
    "SELECT 1",
    0,
    "Z",
    5:32,
    "I",
  >>
  use endpoint <- try(start(ready, [Simple(reply)]))
  let settings =
    default_config()
    |> host("127.0.0.1")
    |> port(endpoint)
    |> user("app_user")
    |> database("")
    |> set_pool_size(1)
    |> tls(TlsOff)
  use pool <- try(start_pool(settings) |> map_error(inspect))
  let result = record(run_sql("SELECT 1; SELECT 2", _), 1, pool)
  stop_pool(pool)
  result
}

/// A numeric command tag contains no operation word.
pub fn read_empty_tag() {
  let reply = <<"C", 6:32, "0", 0, "Z", 5:32, "I">>
  run_script([Simple(reply)], record(run_sql("SELECT 1", _), 1, _)) |> flatten
}

/// Compare the command tag to an explicit operation name.
pub fn read_insert(name) {
  run_session(first_driver_server.port, insert(name, _))
}

fn insert(name, connection) {
  use Nil <- try(
    run_sql("CREATE TEMP TABLE span_users(id int)", connection)
    |> map_error(inspect),
  )
  let sql = query("INSERT INTO span_users VALUES (1)")
  let request = case name {
    "" -> sql
    label -> named(sql, label)
  }
  record(affected(request, _), 2, connection)
}

fn trace(run, count) {
  run_session(first_driver_server.port, record(run, count, _))
}

fn record(run, count, connection) {
  record_spans_here()
  use _value <- try(run(connection) |> map_error(inspect))
  read_last(count)
}

fn read_last(count) {
  let spans = spans_now()
  case length(spans) == count {
    True -> last(spans) |> replace_error("No recorded span")
    False -> Error("Unexpected sequence of spans: " <> inspect(spans))
  }
}

fn refused(sql, connection) {
  record_spans_here()
  case affected(query(sql), connection) {
    Error(failure) -> read_error_span(get_cause(failure).reason)
    Ok(_) -> Error("Expected statement preparation to fail")
  }
}

fn read_error_span(reason) {
  case reason {
    Server(ServerError(sql_state: UndefinedTable, ..))
    | RequestNotWritable(ZeroByteInString(_)) -> read_last(1)
    other -> Error("Wrong reason for failed prepare: " <> inspect(other))
  }
}

fn after_failure(sql, connection) {
  case affected(query(sql), connection) {
    Error(failure) -> read_after_raise(get_cause(failure).reason, connection)
    Ok(_) -> Error("The statement was supposed to raise")
  }
}

fn read_after_raise(reason, connection) {
  case reason {
    Server(ServerError(sql_state: RaiseException, ..)) ->
      record(affected(query("SELECT 1"), _), 2, connection)
    other -> Error("Expected the warning followed by P0001: " <> inspect(other))
  }
}

fn prepare_warning(connection) {
  let check = command_check(query("DELETE FROM jobs WHERE false"))
  record(validate_queries([[check]], _), 1, connection)
}

fn read_count(connection) {
  let sql = "SELECT 'shared'"
  use _first <- try(
    one(named(query(sql), "first.name"), single(text), connection)
    |> map_error(inspect),
  )
  use _second <- try(
    one(named(query(sql), "second.name"), single(text), connection)
    |> map_error(inspect),
  )
  query(
    "SELECT count(*)::int4 FROM pg_prepared_statements WHERE statement = $1",
  )
  |> parameter(text, sql)
  |> one(single(int), connection)
  |> map_error(inspect)
}

fn export_row(sql, connection) {
  run_copy_to(
    query(sql),
    connection,
    read: single(int),
    from: [],
    with: append_row,
  )
}

fn append_row(rows, value) {
  [value, ..rows]
}

fn export_warning(with_following, connection) {
  use Nil <- try(
    run_sql(warning_function_sql, connection) |> map_error(inspect),
  )
  use span <- try(record(export_row("SELECT pg_temp.warn()", _), 2, connection))
  case with_following {
    False -> Ok(span)
    True -> record(affected(query("SELECT 1"), _), 2, connection)
  }
}

fn write_invalid(connection) {
  use Nil <- try(
    run_sql("CREATE TEMP TABLE traced_rows (x text)", connection)
    |> map_error(inspect),
  )
  record_spans_here()
  let result =
    run_copy_from(
      connection,
      into: table("traced_rows"),
      columns: ["x"],
      rows: [True, False],
      write: write_row,
    )
  case result {
    Error(failure) -> read_writer_failure(get_cause(failure).reason)
    Ok(_) -> Error("The writer returned no field for its only column")
  }
}

fn read_writer_failure(reason) {
  case reason {
    ParameterCountMismatch(1, 0) -> read_last(2)
    other -> Error("Wrong failure for an empty COPY row: " <> inspect(other))
  }
}

fn write_row(valid) {
  case valid {
    True -> [field(text, "first")]
    False -> []
  }
}

@external(erlang, "driver_fake_server_ffi", "start_default_recording")
fn start_default_recording(
  bytes: BitArray,
  steps: List(Exchange),
) -> Result(Int, String)

@external(erlang, "driver_fake_server_ffi", "start_recording")
fn start_recording(
  bytes: BitArray,
  steps: List(Exchange),
) -> Result(Int, String)
