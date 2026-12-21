import dream_errors.{type Error}
import dream_postgres/config.{type Config, type ServerNotice, notices}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection, start_pool}
import gleam/erlang/process.{type Subject, new_subject}
import gleam/pair.{new}
import gleam/result.{map}

/// Starts a pool that sends each notice of the server to a new subject of
/// the calling process.
pub fn start_with_notices(
  config: Config,
) -> Result(#(Connection, Subject(ServerNotice(String))), Error(PostgresError)) {
  let notice_subject = new_subject()
  config
  |> notices(notice_subject)
  |> start_pool
  |> map(new(_, notice_subject))
}

/// The text of a notice for a log line, such as
/// `NOTICE: the table is empty`.
pub fn notice_line(notice: ServerNotice(String)) -> String {
  notice.localized_severity <> ": " <> notice.message
}
