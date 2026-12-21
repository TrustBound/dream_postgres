//// Decode frames over the public connection and listener protocols.
//// A message out of sequence must still have been decoded before it can
//// give a typed phase error. For data, inspect public values as well.

import dream_postgres/config.{notices}
import dream_postgres/error.{
  AwaitingBindComplete, AwaitingParameterDescription, AwaitingParseComplete,
  Server, UnexpectedServerMessage,
}
import dream_postgres/listener.{
  NotificationArrived, listen, start_listener, stop_listener,
}
import dream_postgres/query.{run_sql}
import dream_postgres/raw.{
  ColumnDescription, CommandResult, Null, ParameterDescription, Text,
}
import driver/proxy.{Simple, inject, start_proxy, stop_proxy}
import driver/servers.{first_driver_server}
import fixtures/protocol_peer.{execute_failure, frame, prepare_failure}
import fixtures/query_frames.{command, read_simple}
import fixtures/query_peer.{run_configured}
import fixtures/recorded_peer.{check_cancel_key, read_description}
import fixtures/server_pools.{config}
import gleam/bit_array.{byte_size}
import gleam/erlang/process.{new_subject, receive}
import gleam/result.{map_error, replace_error, try}
import gleam/string.{inspect}

const ready = <<"Z", 5:32, "I">>

/// Unexpected replies must still have a precise message kind.
pub fn check_kind(kind, bytes) {
  expect(
    prepare_failure(bytes),
    UnexpectedServerMessage(kind, AwaitingParseComplete),
  )
}

/// ParseComplete is a legal first response to a Prepare, but not to Bind.
pub fn check_parse(kind, bytes) {
  expect(
    execute_failure(bytes),
    UnexpectedServerMessage(kind, AwaitingBindComplete),
  )
}

/// Complete the first frame, then check that a second is still parsed.
pub fn check_remainder(kind, bytes) {
  expect(
    prepare_failure(bytes),
    UnexpectedServerMessage(kind, AwaitingParameterDescription),
  )
}

/// A valid asynchronous status cannot consume the following statement result.
pub fn check_parameter(bytes) {
  let reply = <<bytes:bits, { command("UPDATE 7") }:bits, ready:bits>>
  expect(read_simple("UPDATE data SET value=1", reply), [
    CommandResult([], "UPDATE 7", 7),
  ])
}

/// Verify the cancellation key with an independent connection.
pub fn check_key(key, bytes) {
  let startup = <<"R", 8:32, 0:32, bytes:bits, ready:bits>>
  expect(check_cancel_key(startup, key), byte_size(key) - 4)
}

/// The public server-text session preserves parameter type IDs.
pub fn check_parameters(bytes) {
  let reply = <<"1", 4:32, bytes:bits, "n", 4:32, ready:bits>>
  use answer <- try(read_description(reply))
  expect(Ok(answer.parameters), [
    ParameterDescription(23),
    ParameterDescription(25),
  ])
}

/// Keep the table, signed attribute and type modifier on each column.
pub fn check_columns(system, bytes) {
  let reply = <<"1", 4:32, "t", 6:32, 0:16, bytes:bits, ready:bits>>
  use answer <- try(read_description(reply))
  expect(Ok(answer.columns), columns(system))
}

/// A row containing a nonempty value, NULL and a present empty value.
pub fn check_row(empty, bytes) {
  let #(fields, cells) = row_fields(empty)
  let reply = <<
    fields:bits,
    bytes:bits,
    { command("SELECT 1") }:bits,
    ready:bits,
  >>
  expect(read_simple("SELECT 1", reply), [CommandResult([cells], "SELECT 1", 1)])
}

/// Retain the numeric portion of the command tag.
pub fn check_tag(bytes) {
  expect(
    read_simple("INSERT INTO t DEFAULT VALUES", <<bytes:bits, ready:bits>>),
    [CommandResult([], "INSERT 0 3", 3)],
  )
}

/// Check the full server cause, including extension fields.
pub fn check_report(expected, bytes) {
  expect(prepare_failure(<<bytes:bits, ready:bits>>), Server(expected))
}

/// Receive a notice while a real public command is in flight.
pub fn check_notice(expected, bytes) {
  let messages = new_subject()
  let reply = Simple(<<bytes:bits, { command("UPDATE 1") }:bits, ready:bits>>)
  use answer <- try(
    run_configured(notices(_, messages), [reply], run_sql("UPDATE data", _)),
  )
  use Nil <- try(map_error(answer, inspect))
  expect(receive(messages, 500) |> replace_error("Notice missing"), expected)
}

/// Inject the notification only after LISTEN has succeeded.
pub fn check_notification(bytes) {
  use #(port, proxy) <- try(start_proxy(first_driver_server.port))
  let result = observe_notification(port, proxy, bytes)
  stop_proxy(proxy)
  result
}

fn observe_notification(port, proxy, bytes) {
  use listener <- try(start_listener(config(port)) |> map_error(inspect))
  let result = receive_job(listener, proxy, bytes)
  stop_listener(listener)
  result
}

fn receive_job(listener, proxy, bytes) {
  let events = new_subject()
  use _subscription <- try(
    listen(listener, "jobs", events) |> map_error(inspect),
  )
  inject(proxy, bytes)
  expect(
    receive(events, 1000) |> replace_error("Notification missing"),
    NotificationArrived("jobs", "done", 4321),
  )
}

fn columns(system) {
  case system {
    True -> [
      ColumnDescription(
        name: <<"ctid">>,
        type_id: 27,
        type_modifier: -1,
        table_id: 16_384,
        column_number: -1,
      ),
    ]
    False -> [
      ColumnDescription(
        name: <<"id">>,
        type_id: 23,
        type_modifier: -1,
        table_id: 16_384,
        column_number: 1,
      ),
      ColumnDescription(
        name: <<"?column?">>,
        type_id: 1043,
        type_modifier: 24,
        table_id: 0,
        column_number: 0,
      ),
    ]
  }
}

fn row_fields(empty) {
  let field = <<"n", 0, 0:32, 0:16, 25:32, -1:16, -1:32, 0:16>>
  case empty {
    True -> #(frame(84, <<0:16>>), [])
    False -> #(frame(84, <<3:16, field:bits, field:bits, field:bits>>), [
      Text(<<"42">>),
      Null,
      Text(<<>>),
    ])
  }
}

fn expect(result, expected) {
  use actual <- try(result)
  case actual == expected {
    True -> Ok(Nil)
    False ->
      Error(
        "Expected " <> inspect(expected) <> ", received " <> inspect(actual),
      )
  }
}
