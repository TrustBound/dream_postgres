//// A connection that reads the server's own encoding as bytes.
////
//// Every pool of Dream Postgres reads texts as UTF-8. This connection
//// starts its session with `client_encoding` set to `SQL_ASCII`, so
//// PostgreSQL converts nothing, and each text of a description or a notice
//// is the server's own bytes. A tool that reads PostgreSQL's own output
//// needs them: the query tree that `debug_print_rewritten` sends in a
//// notice has its lines cut at 78 bytes, inside characters.
////
//// An error is the usual `PostgresError`. Its texts are read as UTF-8,
//// with U+FFFD in place of the bytes that are not.
////
//// ### Read the query tree as bytes <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/query_tree_bytes.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
////
//// ```gleam
//// import dream_errors.{type Error}
//// import dream_postgres/config.{type Config, type ServerNotice}
//// import dream_postgres/error.{type PostgresError}
//// import dream_postgres/server_text.{describe, start_connection, stop_connection}
//// import gleam/list.{filter_map}
//// import gleam/option.{Some}
//// import gleam/result.{map, try}
////
//// const print_query_trees =
////   "-c debug_print_rewritten=on -c debug_pretty_print=on -c client_min_messages=log"
////
//// /// The query tree that PostgreSQL makes for `sql`, as the bytes of its
//// /// notice, in the server's own encoding.
//// pub fn query_tree_bytes(
////   config: Config,
////   sql: BitArray,
//// ) -> Result(List(BitArray), Error(PostgresError)) {
////   use connection <- try(start_connection(config, options: print_query_trees))
////   let described = describe(connection, sql)
////   stop_connection(connection)
////   use described <- map(described)
////   filter_map(described.notices, tree_detail)
//// }
////
//// fn tree_detail(notice: ServerNotice(BitArray)) -> Result(BitArray, Nil) {
////   case notice.message, notice.detail {
////     <<"rewritten parse tree":utf8, _:bytes>>, Some(detail) -> Ok(detail)
////     _, _ -> Error(Nil)
////   }
//// }
//// ```

import dream_errors.{type Error}
import dream_postgres/config.{
  type Config, type ServerNotice, create_request_deadline,
  create_server_text_connection_config, get_connection_settings,
}
import dream_postgres/error.{type PostgresError, ConnectFailed}
import dream_postgres/internal/driver/connection
import dream_postgres/internal/driver/connection/call.{type Connection}
import dream_postgres/internal/driver/connection/event.{type ConnectError}
import dream_postgres/internal/driver/connection/extended_query.{
  load_current_type,
}
import dream_postgres/internal/driver/connection/request_failure.{
  type PrepareError,
}
import dream_postgres/internal/driver/connection/statement.{statement}
import dream_postgres/internal/driver/deadline.{type RequestDeadline}
import dream_postgres/internal/driver/replacement_text.{
  get_text_with_replacements,
}
import dream_postgres/internal/error/failure.{create_queryless_failure, failure}
import dream_postgres/internal/query/driver_executor.{
  type Endpoint, Endpoint, create_prepare_error_reason, get_connect_failure_of,
}
import dream_postgres/raw.{type StatementDescription}
import gleam/erlang/process.{type Subject, new_subject, receive}
import gleam/list.{reverse}
import gleam/option.{None, Some}
import gleam/result.{map_error, try}

/// A connection whose texts are the server's own bytes. Use it from the
/// process that started it: its notices come to that process.
pub opaque type ServerTextConnection {
  ServerTextConnection(
    connection: Connection(BitArray),
    notices: Subject(ServerNotice(BitArray)),
    endpoint: Endpoint,
    deadline: RequestDeadline,
  )
}

/// What PostgreSQL said about a statement, and the notices it sent while
/// it parsed the statement.
pub type Described {
  /// Retains column names as server bytes and notices received during description.
  Described(
    /// The type of each parameter, and the name of each result column as
    /// the server's bytes.
    description: StatementDescription(BitArray),
    /// The notices of this statement, in the order they came.
    notices: List(ServerNotice(BitArray)),
  )
}

/// Starts a connection with `client_encoding` set to `SQL_ASCII`, with the
/// server, the login and the timeouts of `config`. `options` are the
/// session's startup options, as in `-c debug_print_rewritten=on`.
///
/// ## Returns
///
/// - `Ok(ServerTextConnection)`: the connection is logged in
/// - `Error(PostgresError)`: the config is not valid, or the connect or
///   the login failed
///
/// ### Read the query tree as bytes <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/query_tree_bytes.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/config.{type Config, type ServerNotice}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/server_text.{describe, start_connection, stop_connection}
/// import gleam/list.{filter_map}
/// import gleam/option.{Some}
/// import gleam/result.{map, try}
///
/// const print_query_trees =
///   "-c debug_print_rewritten=on -c debug_pretty_print=on -c client_min_messages=log"
///
/// /// The query tree that PostgreSQL makes for `sql`, as the bytes of its
/// /// notice, in the server's own encoding.
/// pub fn query_tree_bytes(
///   config: Config,
///   sql: BitArray,
/// ) -> Result(List(BitArray), Error(PostgresError)) {
///   use connection <- try(start_connection(config, options: print_query_trees))
///   let described = describe(connection, sql)
///   stop_connection(connection)
///   use described <- map(described)
///   filter_map(described.notices, tree_detail)
/// }
///
/// fn tree_detail(notice: ServerNotice(BitArray)) -> Result(BitArray, Nil) {
///   case notice.message, notice.detail {
///     <<"rewritten parse tree":utf8, _:bytes>>, Some(detail) -> Ok(detail)
///     _, _ -> Error(Nil)
///   }
/// }
/// ```
pub fn start_connection(
  config: Config,
  options options: String,
) -> Result(ServerTextConnection, Error(PostgresError)) {
  let notices = new_subject()
  let settings = get_connection_settings(config)
  let endpoint = Endpoint(host: settings.host, port: settings.port)
  use connection_config <- try(create_server_text_connection_config(
    config,
    options,
    notices,
  ))
  use started <- try(
    connection.start(connection_config)
    |> map_error(start_failure(_, endpoint)),
  )
  Ok(ServerTextConnection(
    connection: started,
    notices:,
    endpoint:,
    deadline: create_request_deadline(settings.query_timeout),
  ))
}

/// Parses and describes `sql`, given in the server's own encoding. The
/// notices that came before the call are dropped, so `Described` holds
/// only the notices of this statement.
///
/// ## Returns
///
/// - `Ok(Described)`: the description and the notices
/// - `Error(PostgresError)`: the server refused the statement, or the
///   connection failed
///
/// ### Read the query tree as bytes <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/query_tree_bytes.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/config.{type Config, type ServerNotice}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/server_text.{describe, start_connection, stop_connection}
/// import gleam/list.{filter_map}
/// import gleam/option.{Some}
/// import gleam/result.{map, try}
///
/// const print_query_trees =
///   "-c debug_print_rewritten=on -c debug_pretty_print=on -c client_min_messages=log"
///
/// /// The query tree that PostgreSQL makes for `sql`, as the bytes of its
/// /// notice, in the server's own encoding.
/// pub fn query_tree_bytes(
///   config: Config,
///   sql: BitArray,
/// ) -> Result(List(BitArray), Error(PostgresError)) {
///   use connection <- try(start_connection(config, options: print_query_trees))
///   let described = describe(connection, sql)
///   stop_connection(connection)
///   use described <- map(described)
///   filter_map(described.notices, tree_detail)
/// }
///
/// fn tree_detail(notice: ServerNotice(BitArray)) -> Result(BitArray, Nil) {
///   case notice.message, notice.detail {
///     <<"rewritten parse tree":utf8, _:bytes>>, Some(detail) -> Ok(detail)
///     _, _ -> Error(Nil)
///   }
/// }
/// ```
pub fn describe(
  connection: ServerTextConnection,
  sql: BitArray,
) -> Result(Described, Error(PostgresError)) {
  let _earlier_notices = get_received_notices(connection.notices, [])
  use description <- try(
    load_current_type(
      statement(sql),
      connection.deadline,
      connection.connection,
    )
    |> map_error(describe_failure(_, connection.endpoint, sql)),
  )
  Ok(Described(
    description:,
    notices: get_received_notices(connection.notices, []),
  ))
}

/// Stops the connection.
///
/// ### Read the query tree as bytes <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/query_tree_bytes.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_errors.{type Error}
/// import dream_postgres/config.{type Config, type ServerNotice}
/// import dream_postgres/error.{type PostgresError}
/// import dream_postgres/server_text.{describe, start_connection, stop_connection}
/// import gleam/list.{filter_map}
/// import gleam/option.{Some}
/// import gleam/result.{map, try}
///
/// const print_query_trees =
///   "-c debug_print_rewritten=on -c debug_pretty_print=on -c client_min_messages=log"
///
/// /// The query tree that PostgreSQL makes for `sql`, as the bytes of its
/// /// notice, in the server's own encoding.
/// pub fn query_tree_bytes(
///   config: Config,
///   sql: BitArray,
/// ) -> Result(List(BitArray), Error(PostgresError)) {
///   use connection <- try(start_connection(config, options: print_query_trees))
///   let described = describe(connection, sql)
///   stop_connection(connection)
///   use described <- map(described)
///   filter_map(described.notices, tree_detail)
/// }
///
/// fn tree_detail(notice: ServerNotice(BitArray)) -> Result(BitArray, Nil) {
///   case notice.message, notice.detail {
///     <<"rewritten parse tree":utf8, _:bytes>>, Some(detail) -> Ok(detail)
///     _, _ -> Error(Nil)
///   }
/// }
/// ```
pub fn stop_connection(connection: ServerTextConnection) -> Nil {
  connection.stop(connection.connection)
}

// The notices in the mailbox, in the order they came. The connection
// process sends each notice of a request before it answers the request,
// so after the answer the mailbox holds them all.
fn get_received_notices(
  notices: Subject(ServerNotice(BitArray)),
  received: List(ServerNotice(BitArray)),
) -> List(ServerNotice(BitArray)) {
  case receive(notices, 0) {
    Ok(notice) -> get_received_notices(notices, [notice, ..received])
    Error(Nil) -> reverse(received)
  }
}

fn start_failure(
  connect_error: ConnectError(BitArray),
  endpoint: Endpoint,
) -> Error(PostgresError) {
  get_connect_failure_of(
    connect_error,
    endpoint.host,
    endpoint.port,
    get_text_with_replacements,
  )
  |> ConnectFailed
  |> create_queryless_failure
}

fn describe_failure(
  prepare_error: PrepareError(BitArray),
  endpoint: Endpoint,
  sql: BitArray,
) -> Error(PostgresError) {
  failure(
    None,
    Some(get_text_with_replacements(sql)),
    create_prepare_error_reason(
      prepare_error,
      endpoint,
      get_text_with_replacements,
    ),
  )
}
