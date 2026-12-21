//// A prepare of one statement before a schema change, and a
//// `describe_current` or a prepare after it, on a connection of its own.

import dream_postgres/internal/driver/connection.{stop}
import dream_postgres/internal/driver/connection/call.{type Connection}
import dream_postgres/internal/driver/connection/extended_query.{
  load_current_type, prepare, run,
}
import dream_postgres/internal/driver/connection/outcome.{type Outcome}
import dream_postgres/internal/driver/connection/request_failure.{
  type PrepareError, type RunError,
}
import dream_postgres/internal/driver/connection/statement.{statement}
import dream_postgres/internal/driver/deadline.{Within}
import dream_postgres/raw.{type StatementDescription}
import driver/server_connection.{run_control_simple_query, start_connection}
import gleam/result.{map_error, replace, try}
import gleam/string.{inspect}

/// What a prepare and a run of `select_all_sql` gave after a schema
/// change, when the cache held the statement from before it.
pub type StaleOutcome {
  StaleOutcome(
    prepared: StatementDescription(String),
    ran: Result(Outcome(String), RunError(String)),
  )
}

/// The table of the tests: a temporary table of three integer columns, so
/// each connection has its own.
const create_table_sql =
  "CREATE TEMPORARY TABLE prepared_after_change (a int, b int, c int)"

/// The statement that each test prepares and runs.
pub const select_all_sql = "SELECT * FROM prepared_after_change"

/// Makes the table on a connection to `port`, prepares `select_all_sql`,
/// runs `change_sql`, and gives the server's description of the same SQL
/// now, with `describe_current`. Gives the two descriptions, first and
/// second.
pub fn prepare_around_change(
  port: Int,
  change_sql: String,
) -> Result(
  #(StatementDescription(String), StatementDescription(String)),
  String,
) {
  use connection <- try(start_connection(port))
  let descriptions = {
    use Nil <- try(run_control_simple_query(create_table_sql, connection))
    use first <- try(prepare_select_all(connection))
    use Nil <- try(run_control_simple_query(change_sql, connection))
    use second <- try(describe_select_all(connection))
    Ok(#(first, second))
  }
  stop(connection)
  descriptions
}

/// Makes the table on a connection to `port`, prepares `select_all_sql`,
/// runs `change_sql`, describes the same SQL with `describe_current`, and
/// then runs it. Gives `Ok(Nil)` when the run worked.
pub fn run_after_changed_prepare(
  port: Int,
  change_sql: String,
) -> Result(Nil, String) {
  use connection <- try(start_connection(port))
  let ran = {
    use Nil <- try(run_control_simple_query(create_table_sql, connection))
    use _first <- try(prepare_select_all(connection))
    use Nil <- try(run_control_simple_query(change_sql, connection))
    use _second <- try(describe_select_all(connection))
    run(statement(select_all_sql), [], [], Within(5000), connection)
    |> replace(Nil)
    |> map_error(inspect)
  }
  stop(connection)
  ran
}

/// Makes the table on a connection to `port`, prepares `select_all_sql`,
/// runs `change_sql`, prepares the same SQL again, from the cache, and
/// runs it.
pub fn prepare_and_run_after_change(
  port: Int,
  change_sql: String,
) -> Result(StaleOutcome, String) {
  use connection <- try(start_connection(port))
  let outcome = {
    use Nil <- try(run_control_simple_query(create_table_sql, connection))
    use _first <- try(prepare_select_all(connection))
    use Nil <- try(run_control_simple_query(change_sql, connection))
    use prepared <- try(prepare_select_all(connection))
    let ran = run(statement(select_all_sql), [], [], Within(5000), connection)
    Ok(StaleOutcome(prepared:, ran:))
  }
  stop(connection)
  outcome
}

/// Starts a connection to `port`, stops it, and asks it for the server's
/// description of `select_all_sql`.
pub fn describe_on_stopped_connection(
  port: Int,
) -> Result(Result(StatementDescription(String), PrepareError(String)), String) {
  use connection <- try(start_connection(port))
  stop(connection)
  Ok(load_current_type(statement(select_all_sql), Within(5000), connection))
}

fn prepare_select_all(
  connection: Connection(String),
) -> Result(StatementDescription(String), String) {
  prepare(statement(select_all_sql), Within(5000), connection)
  |> map_error(inspect)
}

fn describe_select_all(
  connection: Connection(String),
) -> Result(StatementDescription(String), String) {
  load_current_type(statement(select_all_sql), Within(5000), connection)
  |> map_error(inspect)
}
