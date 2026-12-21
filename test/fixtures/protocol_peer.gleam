//// Backend protocol replies sent to a real public client. The caller
//// asserts the typed error as well as the exact phase that rejected it.

import dream_errors.{type Error, get_cause}
import dream_postgres/codec.{field, int}
import dream_postgres/config.{
  CacheStatements, NoStatementCache, notices, password,
}
import dream_postgres/copy.{run_copy_from}
import dream_postgres/error.{type PostgresError, type Reason}
import dream_postgres/query.{affected, query, run_sql}
import dream_postgres/raw.{StatementDescription}
import dream_postgres/server_text.{start_connection, stop_connection}
import dream_postgres/table.{table}
import driver/fake_server.{Answer, ScramFinal, start_fake_server}
import driver/proxy.{Closing, CopyReply, Execute, Portal, Prepare, Simple}
import fixtures/column_description.{new}
import fixtures/query_peer.{
  describe_statement, run_configured, run_script, run_with_cache,
}
import fixtures/server_pools.{config}
import gleam/bit_array.{byte_size}
import gleam/erlang/process.{new_subject, receive}
import gleam/result.{map_error, replace_error, try}
import gleam/string.{inspect, repeat}

const sql = "SELECT 41"

/// A length-prefixed PostgreSQL protocol v3 message.
pub fn frame(tag, body) {
  <<tag, { byte_size(body) + 4 }:32, body:bits>>
}

/// An ordinary server error which must be followed by ReadyForQuery.
pub fn refusal() {
  frame(69, <<"SERROR", 0, "VERROR", 0, "C42601", 0, "Msyntax error", 0, 0>>)
}

/// Observe a failure during Parse and Describe.
pub fn prepare_failure(bytes) {
  read_failure(run_script([Prepare(bytes)], affected(query(sql), _)))
}

/// Observe a failure during Bind and Execute.
pub fn execute_failure(bytes) {
  read_failure(
    run_script([description(), Execute(bytes)], affected(query(sql), _)),
  )
}

/// Observe a failure while executing simple SQL.
pub fn sql_failure(bytes) {
  read_failure(run_script([Simple(bytes)], run_sql(sql, _)))
}

/// Observe a failure during statement eviction.
pub fn close_failure(bytes) {
  read_failure(
    run_with_cache(CacheStatements(1), [Closing(bytes)], affected(query(sql), _)),
  )
}

/// Observe a failure on a connection without cached statements.
pub fn portal_failure(bytes) {
  read_failure(
    run_with_cache(NoStatementCache, [description(), Portal(bytes)], affected(
      query(sql),
      _,
    )),
  )
}

/// Before authentication even a ParameterStatus or notification is out of order.
pub fn login_failure(bytes) {
  open_session(Answer(bytes), "fixture")
}

/// Simulate a first challenge from a peer with no real credentials.
pub fn challenge_failure(challenge) {
  let data = frame(82, <<11:32, challenge:utf8>>)
  login_failure(<<"R", 23:32, 10:32, "SCRAM-SHA-256", 0, 0, data:bits>>)
}

/// Use a nonce chosen by the client and reject an invalid server final.
pub fn final_failure(message) {
  open_session(ScramFinal(message), "fixture")
}

/// Return the typed refusal when no password is supplied.
pub fn missing_password() {
  open_session(Answer(<<"R", 12:32, 5:32, 1, 2, 3, 4>>), "")
}

/// Exercise the boundary one byte beyond the maximum password length.
pub fn long_password() {
  open_session(Answer(<<"R", 8:32, 3:32>>), repeat("x", 65_531))
}

fn open_session(behavior, secret) {
  use #(port, _peer) <- try(start_fake_server(behavior))
  case start_connection(config(port) |> password(secret), options: "") {
    Error(failure) -> Ok(get_cause(failure).reason)
    Ok(session) -> {
      stop_connection(session)
      Error("Expected a failed startup")
    }
  }
}

/// The server replies while the client is still writing a COPY.
pub fn write_failure(bytes) {
  let steps = [
    description(),
    CopyReply(<<"1", 4:32, "2", 4:32, "G", 9:32, 1, 1:16, 1:16, bytes:bits>>),
  ]
  read_failure(
    run_script(steps, run_copy_from(
      _,
      into: table("items"),
      columns: ["answer"],
      rows: [1],
      write: fields,
    )),
  )
}

/// Notices are asynchronous in every query phase. Wait for both the notice
/// and the result of the interrupted statement.
pub fn read_notice() {
  let events = new_subject()
  let notice =
    frame(78, <<"SNOTICE", 0, "VNOTICE", 0, "C00000", 0, "Mprogress", 0, 0>>)
  let reply =
    Execute(<<
      "2",
      4:32,
      notice:bits,
      "C",
      13:32,
      "SELECT 0",
      0,
      "Z",
      5:32,
      "I",
    >>)
  use result <- try(
    run_configured(notices(_, events), [description(), reply], affected(
      query(sql),
      _,
    )),
  )
  use count <- try(map_error(result, inspect))
  use event <- try(
    receive(events, 1000) |> replace_error("No notice delivered"),
  )
  Ok(#(event.message, count))
}

fn fields(value) {
  [field(int, value)]
}

fn description() {
  describe_statement(
    StatementDescription(parameters: [], columns: [new("answer", 23)]),
  )
}

fn read_failure(
  observation: Result(Result(a, Error(PostgresError)), String),
) -> Result(Reason, String) {
  use answer <- try(observation)
  case answer {
    Error(failure) -> Ok(get_cause(failure).reason)
    Ok(_) -> Error("Expected the server response to fail the operation")
  }
}
