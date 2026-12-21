//// Server text as seen through the public description and error APIs.
//// A one-use peer checks the startup options and the exact Parse payload.

import dream_errors.{get_cause}
import dream_postgres/error.{Server}
import dream_postgres/server_text.{describe, start_connection, stop_connection}
import driver/fake_server.{ByteSession, start_fake_server}
import driver/test_tracer.{install_test_tracer, next_span, record_spans_here}
import fixtures/protocol_peer.{frame}
import fixtures/server_pools.{config}
import gleam/list.{first}
import gleam/result.{map_error, replace_error, try}
import gleam/string.{inspect}

const sql = <<"SELECT 1">>

/// Require an SQL_ASCII session and exact SQL bytes before accepting a reply.
pub fn send_bytes(query) {
  use answer <- try(run_description(query, success(<<>>)))
  use described <- try(answer |> map_error(inspect))
  Ok(described.description.columns)
}

/// Read a non-UTF-8 name without normalization.
pub fn read_column() {
  let row =
    frame(84, <<1:16, 0xC6, 0xFC, 0, 0:32, 0:16, 23:32, 4:16, -1:32, 0:16>>)
  let reply = <<"1", 4:32, "t", 6:32, 0:16, row:bits, "Z", 5:32, "I">>
  use answer <- try(run_description(sql, reply))
  use described <- try(answer |> map_error(inspect))
  use column <- try(
    first(described.description.columns) |> replace_error("No column returned"),
  )
  Ok(column.name)
}

/// Notices belong to the statement, with the session bytes intact.
pub fn read_notice_bytes() {
  let notice =
    frame(78, <<"SNOTICE", 0, "VNOTICE", 0, "C00000", 0, "Mx", 0xC6, 0, 0>>)
  use answer <- try(run_description(sql, success(notice)))
  use described <- try(answer |> map_error(inspect))
  use notice <- try(
    first(described.notices) |> replace_error("No notice returned"),
  )
  Ok(notice.message)
}

/// Observe actual OpenTelemetry data with and without valid UTF-8 text.
pub fn read_span(query) {
  install_test_tracer()
  record_spans_here()
  use _columns <- try(send_bytes(query))
  next_span()
}

/// Read the public diagnostic after the server sends an invalid byte sequence.
pub fn read_refusal(bytes) {
  let report =
    frame(69, <<
      "SERROR",
      0,
      "VERROR",
      0,
      "C42601",
      0,
      "M",
      bytes:bits,
      0,
      "Ddetail",
      0,
      "P8",
      0,
      "Fscan.l",
      0,
      "L1244",
      0,
      "Rscanner_yyerror",
      0,
      "Znew",
      0,
      0,
    >>)
  use answer <- try(run_description(sql, <<report:bits, "Z", 5:32, "I">>))
  case answer {
    Error(failure) -> read_reason(get_cause(failure).reason)
    Ok(_) -> Error("Expected a rejected statement")
  }
}

/// Read just the UTF-8 message of the public error.
pub fn read_message(bytes) {
  use report <- try(read_refusal(bytes))
  Ok(report.message)
}

fn read_reason(reason) {
  case reason {
    Server(report) -> Ok(report)
    other -> Error(inspect(other))
  }
}

fn success(extra) {
  <<"1", 4:32, "t", 6:32, 0:16, extra:bits, "n", 4:32, "Z", 5:32, "I">>
}

fn run_description(query, reply) {
  use #(port, _peer) <- try(start_fake_server(ByteSession(query, reply)))
  use session <- try(
    start_connection(config(port), options: "") |> map_error(inspect),
  )
  let result = describe(session, query)
  stop_connection(session)
  Ok(result)
}
