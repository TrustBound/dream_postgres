//// Speak only PostgreSQL protocol v3 on a loopback connection. The initial
//// Prepare describes the public COPY target. The following Parse, Bind,
//// Execute and Sync must use unnamed objects and request no result formats.

import dream_errors.{type Error, get_cause}
import dream_postgres/codec.{bytea, field, int}
import dream_postgres/config.{
  TimeoutAfter, notices, set_cancel_timeout, set_query_timeout,
}
import dream_postgres/copy.{run_copy_from, run_copy_to}
import dream_postgres/error.{type PostgresError, type Reason}
import dream_postgres/pool.{add_connection_interceptor, run_with_connection}
import dream_postgres/query.{query, run_sql}
import dream_postgres/raw.{StatementDescription}
import dream_postgres/row.{single}
import dream_postgres/table.{table}
import driver/proxy.{
  CheckFrames, CopyCancel, CopyReply, QuietCopy, RejectWrite, Simple,
  mark_last_row, watch_write,
}
import fixtures/column_description.{new}
import fixtures/copy_streams.{header}
import fixtures/interceptors.{replace_sql}
import fixtures/protocol_peer.{frame, shutdown_reply}
import fixtures/query_peer.{describe_statement, run_configured, run_script}
import gleam/bit_array.{from_string}
import gleam/erlang/process.{new_subject, receive, send, sleep}
import gleam/list.{append, reverse}
import gleam/result.{flatten, map_error, replace_error, try}
import gleam/string.{inspect, repeat}

const parsed = <<"1", 4:32, "2", 4:32>>

const reading = <<"G", 9:32, 1, 1:16, 1:16>>

const writing = <<"H", 9:32, 1, 1:16, 1:16>>

const ready = <<"Z", 5:32, "I">>

const sync = <<"S", 4:32>>

const done = <<"c", 4:32, "S", 4:32>>

const failed = <<"f", 34:32, "the client abandoned the COPY", 0, "S", 4:32>>

const refused = <<
  "f",
  39:32,
  "COPY is not supported by this step",
  0,
  "S",
  4:32,
>>

const two = <<"C", 11:32, "COPY 2", 0, "Z", 5:32, "I">>

const probe = <<"C", 13:32, "SELECT 1", 0, "Z", 5:32, "I">>

/// Match every byte including both Sync messages and the driver's binary header.
pub fn read_import() {
  let request = <<
    { frame(80, <<0, "COPY t FROM STDIN", 0, 0:16>>) }:bits,
    "B",
    12:32,
    0,
    0,
    0:16,
    0:16,
    0:16,
    "E",
    9:32,
    0,
    0:32,
    sync:bits,
  >>
  run_import([
    CheckFrames(request, begin_import()),
    CheckFrames(data_and_end(), two),
  ])
}

/// A server completion received only after the exact contents and CopyDone.
pub fn read_complete() {
  run_import([CopyReply(begin_import()), CheckFrames(data_and_end(), two)])
}

/// Reject unexpected data before CopyInResponse or after the final Sync.
pub fn read_quiet_import(before_start) {
  case before_start {
    True ->
      run_import([QuietCopy(begin_import()), CheckFrames(data_and_end(), two)])
    False -> run_import([CopyReply(begin_import()), QuietCopy(two)])
  }
}

/// A complete binary tuple whose payload occupies one or more CopyData frames.
pub fn read_pieces(size) {
  let payload = from_string(repeat("x", size))
  let row = <<
    { header(flags: 0, extension: <<>>) }:bits,
    1:16,
    size:32,
    payload:bits,
    65_535:16,
  >>
  let expected = case row {
    <<full:bytes-size(65_536), tail:bits>> if tail != <<>> -> <<
      { frame(100, full) }:bits,
      { frame(100, tail) }:bits,
      done:bits,
    >>
    _ -> <<{ frame(100, row) }:bits, done:bits>>
  }
  let steps = [
    description(17),
    CopyReply(begin_import()),
    CheckFrames(expected, <<"C", 11:32, "COPY 1", 0, ready:bits>>),
  ]
  use result <- try(run_script(steps, store(_, [payload], write_bytes)))
  Ok(map_error(result, reason))
}

/// The client has to send a single Sync to recover after a midstream error.
pub fn read_early_error() {
  let failure = invalid_row()
  let steps = [
    description(23),
    CopyReply(<<{ begin_import() }:bits, failure:bits>>),
    CheckFrames(sync, <<"Z", 5:32, "E">>),
  ]
  use result <- try(run_script(steps, store(_, [1, 2], write_int)))
  Ok(map_error(result, reason))
}

/// Two tuples and the header fill 122 complete frames. The next
/// callback marks the final row, sent together with the binary trailer.
/// The peer waits for that last write before returning a server error.
pub fn read_interrupted_write() {
  let payload = from_string(repeat("x", 122 * 65_536 - 31))
  let watch = watch_write()
  let steps = [
    description(17),
    RejectWrite(watch, begin_import(), invalid_row()),
  ]
  use result <- try(
    run_configured(
      set_query_timeout(_, TimeoutAfter(4000)),
      steps,
      store(_, [#(payload, False), #(<<>>, False), #(<<>>, True)], write_marked(
        watch,
        _,
      )),
    ),
  )
  Ok(map_error(result, reason))
}

/// A second Sync would arrive ahead of the following simple query.
pub fn read_late_error() {
  let response = <<{ invalid_row() }:bits, ready:bits>>
  run_import([CopyReply(begin_import()), CheckFrames(data_and_end(), response)])
}

/// Check the caller's CopyFail, then keep the producer error after the peer reply.
pub fn read_abandoned_input() {
  let steps = [
    description(23),
    CopyReply(begin_import()),
    CheckFrames(failed, abandoned()),
  ]
  use result <- try(run_script(steps, store(_, [1, 3_000_000_000], write_int)))
  Ok(map_error(result, reason))
}

/// Hold the cancel connection open. No CopyFail can be sent until the
/// server has taken the cancellation. Optionally send CopyInResponse late.
pub fn read_input_cancel(late, confirmed) {
  let #(before, after) = case late {
    True -> #(parsed, reading)
    False -> #(begin_import(), <<>>)
  }
  let steps = [
    description(23),
    CopyCancel(before, after),
    CheckFrames(failed, cancel_reply(confirmed)),
  ]
  use result <- try(
    run_configured(short_wait, steps, store(_, [1, 2], write_slowly)),
  )
  Ok(map_error(result, reason))
}

/// A malformed COPY count is a protocol failure even after CopyDone.
pub fn read_invalid_count() {
  let steps = [
    description(23),
    CopyReply(begin_import()),
    CheckFrames(data_and_end(), <<"C", 11:32, "COPY x", 0>>),
  ]
  use result <- try(run_script(steps, store(_, [1, 2], write_int)))
  Ok(map_error(result, reason))
}

/// Fail while the client is writing and preserve the complete server report.
pub fn read_fatal() {
  read_unexpected(<<{ begin_import() }:bits, { shutdown_reply() }:bits>>)
}

/// The wrong direction completes as a non-started operation.
pub fn read_reversed() {
  read_unexpected(<<
    parsed:bits,
    writing:bits,
    "d",
    6:32,
    "1\n",
    "c",
    4:32,
    "C",
    11:32,
    "COPY 1",
    0,
    ready:bits,
  >>)
}

/// The statement ran, but returned a row instead of opening the stream.
pub fn read_statement() {
  read_unexpected(<<parsed:bits, "D", 11:32, 1:16, 1:32, "1", probe:bits>>)
}

/// The server starts sending data before acknowledging Parse.
pub fn read_premature() {
  read_unexpected(reading)
}

/// Consume both rows, observe the notice in the middle and check the count.
pub fn read_export() {
  let events = new_subject()
  let notice =
    frame(78, <<"SNOTICE", 0, "VNOTICE", 0, "C00000", 0, "Mhello", 0, 0>>)
  let reply = <<
    parsed:bits,
    writing:bits,
    { first_row() }:bits,
    notice:bits,
    { last_row() }:bits,
  >>
  let steps = [description(23), CopyReply(reply)]
  use answer <- try(
    run_configured(notices(_, events), steps, export(_, [], collect)),
  )
  use values <- try(map_error(answer, inspect))
  use event <- try(
    receive(events, 1000) |> replace_error("Expected a COPY notice"),
  )
  Ok(#(reverse(values), event.message))
}

/// After giving up, the reader must skip later rows and consume ReadyForQuery.
pub fn read_abandoned_output() {
  let invalid = frame(100, <<1:16, 1:32, 0>>)
  let reply = <<
    parsed:bits,
    writing:bits,
    { first_row() }:bits,
    invalid:bits,
    { last_row() }:bits,
  >>
  let steps = [description(23), CopyReply(reply), Simple(probe)]
  let seen = new_subject()
  use response <- try(run_script(steps, export_and_probe(seen, _)))
  use result <- try(response |> map_error(inspect) |> flatten)
  Ok(#(map_error(result, reason), drain(seen, [])))
}

/// Drop all data whether the stream starts before or after cancellation.
pub fn read_output_cancel(late) {
  let #(before, after) = case late {
    True -> #(parsed, writing)
    False -> #(<<parsed:bits, writing:bits>>, <<>>)
  }
  let seen = new_subject()
  let steps = [
    description(23),
    CopyCancel(before, <<after:bits, { first_row() }:bits, { last_row() }:bits>>),
  ]
  use result <- try(
    run_configured(short_wait, steps, export(_, 0, observe(seen))),
  )
  Ok(#(map_error(result, reason), drain(seen, [])))
}

/// A reversed COPY requires CopyFail. A duplex COPY requires CopyDone.
pub fn read_refusal(both, server_error) {
  let #(initial, ending, reply) = case both {
    True -> #(<<"W", 7:32, 0, 0:16>>, done, <<"c", 4:32, two:bits>>)
    False -> #(reading, refused, refusal_reply(server_error))
  }
  let steps = [
    description(23),
    CopyReply(<<parsed:bits, initial:bits>>),
    CheckFrames(ending, reply),
  ]
  use result <- try(run_script(steps, export(_, [], collect)))
  Ok(map_error(result, reason))
}

fn cancel_reply(confirmed) {
  case confirmed {
    True -> abandoned()
    False -> <<{ invalid_row() }:bits, ready:bits>>
  }
}

fn refusal_reply(server_error) {
  case server_error {
    True -> abandoned()
    False -> two
  }
}

fn begin_import() {
  <<parsed:bits, reading:bits>>
}

fn data_and_end() {
  let data = <<
    { header(flags: 0, extension: <<>>) }:bits,
    1:16,
    4:32,
    1:32,
    1:16,
    4:32,
    2:32,
    65_535:16,
  >>
  <<{ frame(100, data) }:bits, done:bits>>
}

fn invalid_row() {
  frame(69, <<
    "SERROR",
    0,
    "VERROR",
    0,
    "C22P02",
    0,
    "Minvalid input syntax for type integer: \"x\"",
    0,
    0,
  >>)
}

fn abandoned() {
  let message =
    frame(69, <<
      "SERROR",
      0,
      "VERROR",
      0,
      "C57014",
      0,
      "MCOPY from stdin failed: the client abandoned the COPY",
      0,
      0,
    >>)
  <<message:bits, ready:bits>>
}

fn first_row() {
  frame(100, <<{ header(flags: 0, extension: <<>>) }:bits, 1:16, 4:32, 1:32>>)
}

fn last_row() {
  <<{ frame(100, <<1:16, 4:32, 2:32, 65_535:16>>) }:bits, "c", 4:32, two:bits>>
}

fn description(oid) {
  describe_statement(StatementDescription([], [new("id", oid)]))
}

fn reason(failure: Error(PostgresError)) -> Reason {
  get_cause(failure).reason
}

fn run_import(exchanges) {
  use answer <- try(
    run_script(
      [description(23), ..append(exchanges, [Simple(probe)])],
      run_with_connection(_, run: store_and_probe),
    ),
  )
  use result <- try(answer |> map_error(inspect) |> flatten)
  Ok(map_error(result, reason))
}

fn store_and_probe(held) {
  let target =
    add_connection_interceptor(held, using: replace_sql("COPY t FROM STDIN"))
  let outcome = store(target, [1, 2], write_int)
  use Nil <- try(run_sql("SELECT 1", held) |> map_error(inspect))
  Ok(outcome)
}

fn store(pool, rows, write) {
  run_copy_from(pool, into: table("t"), columns: ["id"], rows:, write:)
}

fn write_int(value) {
  [field(int, value)]
}

fn write_marked(watch, row) {
  let #(value, last) = row
  case last {
    True -> mark_last_row(watch)
    False -> Nil
  }
  write_bytes(value)
}

fn write_bytes(value) {
  [field(bytea, value)]
}

fn write_slowly(value) {
  case value {
    2 -> sleep(600)
    _ -> Nil
  }
  write_int(value)
}

fn short_wait(settings) {
  settings |> set_query_timeout(TimeoutAfter(200)) |> set_cancel_timeout(1000)
}

fn read_unexpected(reply) {
  use answer <- try(
    run_script([description(23), CopyReply(reply)], store(_, [1, 2], write_int)),
  )
  Ok(map_error(answer, reason))
}

fn export(pool, from, fold) {
  run_copy_to(
    query("SELECT 1 AS id"),
    pool,
    read: single(int),
    from:,
    with: fold,
  )
}

fn collect(rows, value) {
  [value, ..rows]
}

fn observe(seen) {
  fn(count, value) {
    send(seen, value)
    count + 1
  }
}

fn export_and_probe(seen, pool) {
  run_with_connection(pool, run: check_next(seen, _))
}

fn check_next(seen, held) {
  let result = export(held, 0, observe(seen))
  use Nil <- try(run_sql("SELECT 1", held) |> map_error(inspect))
  Ok(result)
}

fn drain(seen, rows) {
  case receive(seen, 0) {
    Ok(value) -> drain(seen, [value, ..rows])
    Error(Nil) -> reverse(rows)
  }
}
