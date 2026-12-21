import dream_errors.{type Error}
import dream_postgres/codec.{text}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection, add_connection_interceptor}
import dream_postgres/query.{one, query}
import dream_postgres/row.{single}
import snippets/request_tagging.{tag_with_app_name}

/// The SQL text that the server runs, with the tag in front of it.
pub fn current_sql(
  connection: Connection,
) -> Result(String, Error(PostgresError)) {
  query("SELECT current_query()")
  |> one(
    single(text),
    add_connection_interceptor(connection, using: tag_with_app_name),
  )
}
