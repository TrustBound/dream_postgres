//// Replay saved PostgreSQL replies at the loopback boundary. Logins use
//// protocol 3.0. The negotiation test also passes through the original
//// version from each capture before adapting 3.2 for the later tests.

import dream_errors.{get_cause}
import dream_postgres/config.{
  TimeoutAfter, host, set_pool_size, set_query_timeout,
}
import dream_postgres/error.{
  ClosedByServer, ConnectFailed, ConnectionBroke, QueryTimeout, Server,
  UnsupportedProtocolVersion,
}
import dream_postgres/interceptor.{SqlAnswer}
import dream_postgres/listener.{start_listener, stop_listener}
import dream_postgres/pool.{add_connection_interceptor, start_pool, stop_pool}
import dream_postgres/query.{run_sql}
import dream_postgres/raw.{CommandResult, Text}
import dream_postgres/server_text.{describe, start_connection, stop_connection}
import dream_postgres/sql_state.{sql_state_to_string}
import driver/proxy.{type Exchange, CancelKey, Prepare, Simple}
import driver/server_listener.{listener_config}
import driver/test_files.{read_recording}
import fixtures/protocol_peer.{observe_connection}
import fixtures/server_pools.{config}
import gleam/bit_array.{byte_size, slice}
import gleam/erlang/process.{new_subject, receive, send}
import gleam/erlang/reference.{type Reference}
import gleam/int.{to_string}
import gleam/result.{map_error, replace_error, try}
import gleam/string.{inspect}

const ready = <<"R", 8:32, 0:32, "Z", 5:32, "I">>

/// Confirm the exact negotiation frame and the response to its version.
pub fn negotiate(version) {
  use bytes <- try(read_file(version, "startup"))
  case bytes {
    <<"v", 28:32, 3:16, minor:16, 1:32, "_pq_.dream_test", 0, _:bytes>> ->
      check_negotiation(bytes, minor)
    _ -> Error("Unexpected negotiation frame")
  }
}

/// Check the process ID and secret in the client's actual CancelRequest.
pub fn cancel(version) {
  use bytes <- try(startup(version))
  use key <- try(read_key(bytes))
  check_cancel_key(bytes, key)
}

/// Require a real CancelRequest to carry the exact key given by this peer.
pub fn check_cancel_key(bytes, key) {
  let cancelled = <<
    "E",
    37:32,
    "VERROR",
    0,
    "SERROR",
    0,
    "C57014",
    0,
    "Mcancelled",
    0,
    0,
    "Z",
    5:32,
    "I",
  >>
  use Nil <- try(with_pool(bytes, CancelKey(key, cancelled), read_timeout))
  Ok(byte_size(key) - 4)
}

/// Verify the server version parameter and require a successful startup.
pub fn read_version(version) {
  use bytes <- try(startup(version))
  use value <- try(read_parameter(bytes))
  use Nil <- try(login(bytes))
  Ok(value)
}

/// Close a connection for every proper prefix of a valid startup.
pub fn check_cuts(version) {
  use bytes <- try(startup(version))
  check_message_cuts(bytes)
}

/// Disconnect a real listener after every proper prefix of one message.
pub fn check_message_cuts(bytes) {
  use #(port, tracker) <- try(start_prefixes(bytes))
  // Each login owns exactly one prefix. The listener must finish its
  // failed first attempt before a retry can consume the next prefix.
  let local = listener_config(port, 5000, 5000) |> host("127.0.0.1")
  check_prefixes(local, tracker, 0, byte_size(bytes))
}

/// Observe SQLSTATE via the error from a public simple query.
pub fn read_error(version) {
  use bytes <- try(read_file(version, "error"))
  with_pool(ready, Simple(bytes), read_state)
}

/// Describe the recorded columns through a server-encoded session.
pub fn read_columns(version) {
  use bytes <- try(read_file(version, "rows"))
  use fields <- try(check_fields(bytes))
  let answer = <<"1", 4:32, "t", 6:32, 0:16, fields:bits, "Z", 5:32, "I">>
  use description <- try(read_description(answer))
  Ok(description.columns)
}

/// A public Describe returns the server's own encoded bytes and type IDs.
pub fn read_description(answer) {
  use port <- try(start_recording(ready, [Prepare(answer)]))
  use session <- try(
    start_connection(config(port), options: "") |> map_error(inspect),
  )
  let result = describe(session, <<"SELECT * FROM pg_class">>)
  stop_connection(session)
  use description <- try(result |> map_error(inspect))
  Ok(description.description)
}

/// Observe the exact returned cells using a public SQL interceptor.
pub fn read_cells(version) {
  use bytes <- try(read_file(version, "rows"))
  with_pool(ready, Simple(bytes), read_row)
}

fn read_file(version, kind) {
  read_recording("pg" <> to_string(version) <> "_" <> kind <> ".bin")
}

fn check_negotiation(bytes, minor) {
  case minor {
    0 -> {
      use Nil <- try(login(bytes))
      Ok(0)
    }
    _ -> {
      use port <- try(start_recording(bytes, []))
      use reason <- try(observe_connection(config(port), ""))
      check_rejection(reason)
    }
  }
}

fn check_rejection(reason) {
  case reason {
    ConnectFailed(UnsupportedProtocolVersion(3, minor)) -> Ok(minor)
    other -> Error("Wrong negotiation result: " <> inspect(other))
  }
}

fn startup(version) {
  use bytes <- try(read_file(version, "startup"))
  case bytes {
    <<"v", 28:32, 3:16, _:16, rest:bytes>> ->
      Ok(<<"v", 28:32, 3:16, 0:16, rest:bits>>)
    _ -> Error("Missing negotiation")
  }
}

fn login(bytes) {
  use port <- try(start_recording(bytes, []))
  use session <- try(start_listener(config(port)) |> map_error(inspect))
  stop_listener(session)
  Ok(Nil)
}

fn read_key(bytes) {
  case bytes {
    <<"K", size:32, key:bytes-size(size - 4), "Z", 5:32, "I">> -> Ok(key)
    <<_:8, size:32, _:bytes-size(size - 4), rest:bytes>> -> read_key(rest)
    _ -> Error("No backend key before ReadyForQuery")
  }
}

fn read_parameter(bytes) {
  case bytes {
    <<
      "S",
      size:32,
      "server_version",
      0,
      value:bytes-size(size - 20),
      0,
      _:bytes,
    >> -> Ok(value)
    <<_:8, size:32, _:bytes-size(size - 4), rest:bytes>> -> read_parameter(rest)
    _ -> Error("No server_version parameter")
  }
}

fn read_closed(settings) {
  case start_listener(settings) {
    Ok(listener) -> {
      stop_listener(listener)
      Error("A prefix completed startup")
    }
    Error(problem) -> Ok(get_cause(problem).reason)
  }
}

fn check_prefixes(settings, tracker, index, count) {
  case index == count {
    True -> Ok(count)
    False -> check_prefix(settings, tracker, index, count)
  }
}

fn check_prefix(settings, tracker, index, count) {
  let result = read_closed(settings)
  case result, read_prefix(tracker) {
    Ok(ConnectFailed(ConnectionBroke(ClosedByServer))), Ok(sent)
      if sent == index
    -> check_prefixes(settings, tracker, index + 1, count)
    other, peer ->
      Error(
        "Cut " <> to_string(index) <> " returned " <> inspect(#(other, peer)),
      )
  }
}

// Sizes and text formats stay on the wire. The public description returns
// the name, type ID, modifier, table and column number.
fn check_fields(bytes) {
  case bytes {
    <<
      "T",
      101:32,
      4:16,
      "relname",
      0,
      _:80,
      64:16,
      _:32,
      0:16,
      "int4",
      0,
      _:80,
      4:16,
      _:32,
      0:16,
      "text",
      0,
      _:80,
      65_535:16,
      _:32,
      0:16,
      "ctid",
      0,
      _:80,
      6:16,
      _:32,
      0:16,
      _:bytes,
    >> -> slice(bytes, 0, 102) |> replace_error("Truncated description")
    _ -> Error("Wrong type size or column format")
  }
}

fn with_pool(bytes, step, run) {
  use port <- try(start_recording(bytes, [step]))
  use pool <- try(
    config(port)
    |> set_pool_size(1)
    |> set_query_timeout(TimeoutAfter(250))
    |> start_pool
    |> map_error(inspect),
  )
  let answer = run(pool)
  stop_pool(pool)
  answer
}

fn read_timeout(pool) {
  use reason <- try(failure(pool))
  case reason {
    QueryTimeout(stopped_on_server: True) -> Ok(Nil)
    other ->
      Error("Expected the server to confirm cancellation: " <> inspect(other))
  }
}

fn read_state(pool) {
  use reason <- try(failure(pool))
  case reason {
    Server(report) -> Ok(sql_state_to_string(report.sql_state))
    other -> Error("Expected a server error: " <> inspect(other))
  }
}

fn failure(pool) {
  case run_sql("SELECT 1/0", pool) {
    Error(problem) -> Ok(get_cause(problem).reason)
    Ok(Nil) -> Error("Unexpected success")
  }
}

fn read_row(pool) {
  let replies = new_subject()
  let connection =
    add_connection_interceptor(pool, using: fn(request, next) {
      let result = next(request)
      send(replies, result)
      result
    })
  use Nil <- try(
    run_sql("SELECT * FROM pg_class", connection) |> map_error(inspect),
  )
  read_result(receive(replies, 0))
}

fn read_result(answer) {
  case answer {
    Ok(Ok(SqlAnswer([
      CommandResult([[name, number, empty, Text(_ctid)]], "SELECT 1", 1),
    ]))) -> Ok([name, number, empty])
    other -> Error("Wrong recorded result: " <> inspect(other))
  }
}

@external(erlang, "driver_fake_server_ffi", "start_recording")
fn start_recording(
  bytes: BitArray,
  steps: List(Exchange),
) -> Result(Int, String)

@external(erlang, "driver_fake_server_ffi", "start_prefixes")
fn start_prefixes(bytes: BitArray) -> Result(#(Int, Reference), String)

@external(erlang, "driver_fake_server_ffi", "read_prefix")
fn read_prefix(tracker: Reference) -> Result(Int, String)
