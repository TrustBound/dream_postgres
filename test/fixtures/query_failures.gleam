//// Typed query failures. The simple protocol does not send Sync after a
//// COPY refusal. The extended protocol has to send one more Sync.

import dream_errors.{type Error, get_cause}
import dream_postgres/config.{notices}
import dream_postgres/error.{type PostgresError, get_server_error}
import dream_postgres/query.{affected, query, run_sql}
import dream_postgres/raw.{StatementDescription}
import driver/proxy.{CheckFrames, CheckSingle, Execute, Simple}
import fixtures/protocol_peer.{frame, shutdown_reply}
import fixtures/query_frames.{column_header, command, unique_failure}
import fixtures/query_peer.{describe_statement, run_configured, run_script}
import gleam/erlang/process.{new_subject, receive}
import gleam/result.{replace_error, try}
import gleam/string.{inspect}

const ready = <<"Z", 5:32, "I">>

const out = <<"H", 7:32, 0, 0:16>>

const started = <<"2", 4:32>>

const sync = <<"S", 4:32>>

const done = <<"c", 4:32>>

const refusal = <<"f", 39:32, "COPY is not supported by this step", 0>>

/// Observe a panic after an earlier server error.
pub fn panic_reply() {
  let diagnostic =
    frame(69, <<
      "SPANIC",
      0,
      "VPANIC",
      0,
      "CXX000",
      0,
      "Mcould not write",
      0,
      0,
    >>)
  <<{ unique_failure() }:bits, diagnostic:bits>>
}

/// Check the notice and typed failure before the session ends.
pub fn read_shutdown() {
  let events = new_subject()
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
  let steps = [
    description(),
    Execute(<<started:bits, notice:bits, { shutdown_reply() }:bits>>),
  ]
  use answer <- try(
    run_configured(notices(_, events), steps, affected(
      query("SELECT id FROM t"),
      _,
    )),
  )
  use observed <- try(
    receive(events, 1000)
    |> replace_error("Expected a notice before the fatal report"),
  )
  use error <- try(failure(answer))
  Ok(#(observed.message, get_cause(error).reason))
}

/// Return the number of completed commands and the error of the next one.
pub fn division_reply() {
  let error =
    frame(69, <<
      "SERROR",
      0,
      "VERROR",
      0,
      "C22012",
      0,
      "Mdivision by zero",
      0,
      0,
    >>)
  <<
    { command("BEGIN") }:bits,
    { command("INSERT 0 1") }:bits,
    { column_header("?column?", 0) }:bits,
    error:bits,
    "Z",
    5:32,
    "E",
  >>
}

/// Distinguish a real server report from a completed but unsupported COPY.
pub fn read_report(copy) {
  let reply = case copy {
    True -> <<started:bits, { output() }:bits, ready:bits>>
    False -> <<started:bits, { unique_failure() }:bits, ready:bits>>
  }
  use result <- try(
    run_script([description(), Execute(reply)], affected(query("SELECT 1"), _)),
  )
  use error <- try(failure(result))
  Ok(get_server_error(error))
}

/// End a COPY that cannot run as a query. Verify the exact response bytes.
pub fn read_rejection(simple, both, with_error) {
  let #(begin, end) = select_response(both)
  let reply = end_copy(with_error, both)
  case simple {
    True -> read_simple([Simple(begin), CheckSingle(end, reply)])
    False ->
      read_extended([
        Execute(<<started:bits, begin:bits>>),
        CheckFrames(<<end:bits, sync:bits>>, reply),
      ])
  }
}

/// COPY TO STDOUT can complete normally or fail after its first row.
pub fn read_output(with_error) {
  let body = case with_error {
    True -> <<out:bits, "d", 6:32, "1\n", { unique_failure() }:bits>>
    False -> output()
  }
  read_extended([Execute(<<started:bits, body:bits, ready:bits>>)])
}

/// Count the SELECT after a completed COPY in a multi-statement command.
pub fn read_after_output() {
  let reply = <<
    { output() }:bits,
    { column_header("?column?", 0) }:bits,
    "D",
    11:32,
    1:16,
    1:32,
    "1",
    { command("SELECT 1") }:bits,
    ready:bits,
  >>
  read_simple([Simple(reply)])
}

fn description() {
  describe_statement(StatementDescription([], []))
}

fn failure(result: Result(a, Error(PostgresError))) {
  case result {
    Error(error) -> Ok(error)
    Ok(value) -> Error("Unexpected statement success " <> inspect(value))
  }
}

fn end_copy(with_error, both) {
  case with_error {
    True -> {
      let report =
        frame(69, <<
          "SERROR",
          0,
          "VERROR",
          0,
          "C57014",
          0,
          "MCOPY from stdin failed: COPY is not supported by this step",
          0,
          0,
        >>)
      <<report:bits, ready:bits>>
    }
    False -> complete_copy(both)
  }
}

fn output() {
  <<out:bits, "d", 6:32, "1\n", done:bits, { command("COPY 1") }:bits>>
}

fn read_extended(steps) {
  use answer <- try(
    run_script([description(), ..steps], affected(query("COPY t FROM STDIN"), _)),
  )
  use problem <- try(failure(answer))
  Ok(get_cause(problem).reason)
}

fn read_simple(steps) {
  use answer <- try(run_script(steps, run_sql("COPY t FROM STDIN", _)))
  use problem <- try(failure(answer))
  Ok(get_cause(problem).reason)
}

fn complete_copy(both) {
  let prefix = case both {
    True -> done
    False -> <<>>
  }
  <<prefix:bits, { command("COPY 0") }:bits, ready:bits>>
}

fn select_response(both) {
  case both {
    True -> #(<<"W", 7:32, 0, 0:16>>, done)
    False -> #(<<"G", 7:32, 0, 0:16>>, refusal)
  }
}
