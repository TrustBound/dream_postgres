import dream_errors.{type Error}
import dream_postgres/config.{type Config, type ServerNotice}
import dream_postgres/error.{type PostgresError}
import dream_postgres/server_text.{describe, start_connection, stop_connection}
import gleam/list
import gleam/option.{Some}
import gleam/result

const print_query_trees =
  "-c debug_print_rewritten=on -c debug_pretty_print=on -c client_min_messages=log"

/// The query tree that PostgreSQL makes for `sql`, as the bytes of its
/// notice, in the server's own encoding.
pub fn query_tree_bytes(
  config: Config,
  sql: BitArray,
) -> Result(List(BitArray), Error(PostgresError)) {
  use connection <- result.try(start_connection(
    config,
    options: print_query_trees,
  ))
  let described = describe(connection, sql)
  stop_connection(connection)
  use described <- result.map(described)
  list.filter_map(described.notices, tree_detail)
}

fn tree_detail(notice: ServerNotice(BitArray)) -> Result(BitArray, Nil) {
  case notice.message, notice.detail {
    <<"rewritten parse tree":utf8, _:bytes>>, Some(detail) -> Ok(detail)
    _, _ -> Error(Nil)
  }
}
