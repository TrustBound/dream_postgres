//// The database and peer failures visible through a public login.

import dream_postgres/config.{database, password, tls}
import dream_postgres/error.{ConnectFailed, LoginRefused}
import dream_postgres/sql_state.{sql_state_to_string}
import driver/fake_server.{client_closed, start_login_refusing_server}
import fixtures/protocol_peer.{observe_connection}
import fixtures/server_pools.{config}
import gleam/result.{try}
import gleam/string.{inspect}

/// Read a real PostgreSQL password rejection.
pub fn read_login_severity(port) {
  use report <- try(read_failure(config(port) |> password("wrong")))
  Ok(report.severity)
}

/// Read the SQLSTATE for a database the container does not have.
pub fn read_database_code(port) {
  use report <- try(missing_database(port))
  Ok(sql_state_to_string(report.sql_state))
}

/// Preserve the server's detail about the missing database.
pub fn read_database_message(port) {
  use report <- try(missing_database(port))
  Ok(report.message)
}

/// The refusing endpoint identifies the login failure by SQLSTATE.
pub fn read_refusal_code() {
  use report <- try(refusal())
  Ok(sql_state_to_string(report.sql_state))
}

/// Preserve the severity supplied by the refusing peer.
pub fn read_refusal_severity() {
  use report <- try(refusal())
  Ok(report.severity)
}

/// Wait for the server to observe the client's socket close.
pub fn read_closed(server, security) {
  use #(port, peer) <- try(server)
  use _failure <- try(observe_connection(config(port) |> tls(security), ""))
  client_closed(peer)
}

fn refusal() {
  use #(port, _peer) <- try(start_login_refusing_server())
  read_failure(config(port))
}

fn missing_database(port) {
  read_failure(config(port) |> database("parity_no_such_database"))
}

fn read_failure(settings) {
  use reason <- try(observe_connection(settings, ""))
  case reason {
    ConnectFailed(LoginRefused(report)) -> Ok(report)
    other -> Error("Expected a login refusal, got " <> inspect(other))
  }
}
