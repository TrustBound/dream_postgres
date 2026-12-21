//// Public observations on one checked-out backend. A statement failure
//// must leave the very same connection ready for the next operation.

import dream_errors.{type Error, Failed, get_cause, map_cause}
import dream_postgres/codec.{int, nullable, text}
import dream_postgres/config.{notices, set_pool_size}
import dream_postgres/error.{
  type PostgresError, CommitRolledBack, CopyStatementRefused, PostgresError,
  Server,
}
import dream_postgres/interceptor.{SqlAnswer, StatementAnswer}
import dream_postgres/listener.{
  NotificationArrived, listen, start_listener, stop_listener,
}
import dream_postgres/pool.{
  add_connection_interceptor, run_with_connection, start_pool, stop_pool,
}
import dream_postgres/query.{affected, named, one, parameter, query, run_sql}
import dream_postgres/row.{get_column_at, row, single}
import dream_postgres/server_text.{describe, start_connection, stop_connection}
import dream_postgres/sql_state.{DivisionByZero, sql_state_to_string}
import dream_postgres/transaction.{run_transaction, transaction}
import fixtures/listen_messages.{receive_messages}
import fixtures/server_pools.{config}
import gleam/bit_array.{from_string}
import gleam/erlang/process.{new_subject, receive, send}
import gleam/list.{map}
import gleam/option.{None, Some}
import gleam/result.{map_error, try}
import gleam/string.{inspect}

const classes = "SELECT $1::int4 AS n, relname FROM pg_class WHERE relname = $2"

type CheckFailure {
  Database(PostgresError)
  Unexpected(String)
  RollbackFailure(String, PostgresError)
}

/// Check out one public session for the entire observation.
pub fn run_session(port, run) {
  use pool <- try(
    config(port) |> set_pool_size(1) |> start_pool |> map_error(inspect),
  )
  let result = run_with_connection(pool, run: run)
  stop_pool(pool)
  result |> map_error(inspect) |> result.flatten
}

/// A public description sends no Bind.
pub fn describe_classes(port) {
  use session <- try(
    start_connection(config(port), options: "") |> map_error(inspect),
  )
  let answer = describe(session, from_string(classes))
  stop_connection(session)
  use value <- try(answer |> map_error(inspect))
  Ok(value.description)
}

/// Read only n in binary. The skipped column travels in text format.
pub fn read_cells(connection) {
  let command =
    query(classes)
    |> named("find_class")
    |> parameter(int, 7)
    |> parameter(text, "pg_class")
  let reader = get_column_at(1, int, row)
  let answers = new_subject()
  use _number <- try(
    one(command, reader, observe(connection, answers)) |> map_error(inspect),
  )
  read_result(answers)
}

/// Binding a nullable text produces the text form of true in the raw result.
pub fn bind_null(connection) {
  let command =
    query("SELECT $1::text IS NULL")
    |> named("is_null")
    |> parameter(nullable(text), None)
  let answers = new_subject()
  use _count <- try(
    affected(command, observe(connection, answers)) |> map_error(inspect),
  )
  use result <- try(read_result(answers))
  Ok(result.rows)
}

/// Observe each simple statement, including its affected row count.
pub fn read_tags(sql, connection) {
  let answers = new_subject()
  use Nil <- try(
    run_sql(sql, observe(connection, answers)) |> map_error(inspect),
  )
  case receive(answers, 0) {
    Ok(Ok(SqlAnswer(results))) ->
      Ok(map(results, fn(result) { #(result.tag, result.count) }))
    other -> Error("Expected the SQL answers: " <> inspect(other))
  }
}

/// Run a failing extended query and return its SQLSTATE.
pub fn missing_table(connection) {
  case affected(query("SELECT * FROM no_such_table"), connection) {
    Error(problem) -> read_code(get_cause(problem).reason)
    Ok(_) -> Error("The missing table exists")
  }
}

/// All statements including the recovery query run on the same backend.
pub fn after_error(run, expected, connection) {
  use value <- try(run(connection))
  case value == expected {
    True -> read_tags("SELECT 1", connection)
    False -> Error("Wrong initial failure: " <> inspect(value))
  }
}

/// Check the original report on COMMIT after a failed simple statement.
pub fn abort_transaction(connection) {
  check_abort(connection, divide)
}

/// Explicit rollback clears the previous error and ends the transaction.
pub fn after_rollback(connection) {
  use Nil <- try(run_sql("BEGIN", connection) |> map_error(inspect))
  use Nil <- try(divide(connection) |> map_error(inspect))
  use Nil <- try(run_sql("ROLLBACK", connection) |> map_error(inspect))
  one(query("SELECT 1"), single(int), connection) |> map_error(inspect)
}

/// Observe the actual notice texts, in order, on the subscriber.
pub fn read_notices(port) {
  let subscriber = new_subject()
  use pool <- try(
    config(port)
    |> set_pool_size(1)
    |> notices(subscriber)
    |> start_pool
    |> map_error(inspect),
  )
  let answer =
    run_sql(
      "DO $$ BEGIN RAISE NOTICE 'first'; RAISE NOTICE 'second'; END $$",
      pool,
    )
  stop_pool(pool)
  use Nil <- try(answer |> map_error(inspect))
  use notices <- try(receive_messages(subscriber, count: 2, within: 2000))
  Ok(map(notices, fn(notice) { notice.message }))
}

/// Confirm the new setting on the backend that accepted SET.
pub fn change_parameter(connection) {
  use Nil <- try(
    run_sql("SET application_name = 'driver test'", connection)
    |> map_error(inspect),
  )
  one(query("SHOW application_name"), single(text), connection)
  |> map_error(inspect)
}

/// Receive a notification only after the channel becomes active.
pub fn read_notification(port) {
  use listener <- try(start_listener(config(port)) |> map_error(inspect))
  let answer = notify(port, listener)
  stop_listener(listener)
  answer
}

/// Ordinary queries refuse COPY TO.
pub fn refuse_output(connection) {
  read_copy_refusal("COPY (SELECT 1) TO STDOUT", connection)
}

/// Observe the server's response to CopyFail on COMMIT.
pub fn refuse_input(connection) {
  use Nil <- try(create_table(connection))
  check_abort(connection, refuse_insert)
}

/// An abandoned COPY must leave an empty table on the original session.
pub fn after_input(connection) {
  use Nil <- try(create_table(connection))
  use reason <- try(read_copy_refusal("COPY c FROM STDIN", connection))
  case reason {
    CopyStatementRefused(0) ->
      one(query("SELECT count(*) FROM c"), single(int), connection)
      |> map_error(inspect)
    other -> Error("Wrong COPY rejection: " <> inspect(other))
  }
}

fn observe(connection, answers) {
  add_connection_interceptor(connection, using: fn(request, next) {
    let result = next(request)
    send(answers, result)
    result
  })
}

fn read_result(answers) {
  case receive(answers, 0) {
    Ok(Ok(StatementAnswer(result:, ..))) -> Ok(result)
    other -> Error("Expected the statement result: " <> inspect(other))
  }
}

fn read_code(reason) {
  case reason {
    Server(report) -> Ok(sql_state_to_string(report.sql_state))
    other -> Error("Expected a server failure: " <> inspect(other))
  }
}

fn check_abort(connection, run) {
  let plan =
    transaction(
      connection,
      database: Database,
      rollback_also_failed: rollback_failed,
    )
  case run_transaction(plan, run) {
    Error(problem) -> read_commit(get_cause(problem))
    Ok(_) -> Error("Expected COMMIT to report a rollback")
  }
}

fn rollback_failed(cause, failure) {
  RollbackFailure(inspect(cause), failure)
}

fn read_commit(cause) {
  case cause {
    Database(PostgresError(reason: CommitRolledBack(Some(report)), ..)) ->
      Ok(sql_state_to_string(report.sql_state))
    other ->
      Error("Expected the original failure on commit: " <> inspect(other))
  }
}

fn divide(connection) {
  case run_sql("SELECT 1/0", connection) {
    Error(problem) -> check_division(problem)
    Ok(Nil) -> unexpected("Division by zero succeeded")
  }
}

fn check_division(problem: Error(PostgresError)) {
  case get_cause(problem).reason {
    Server(report) if report.sql_state == DivisionByZero -> Ok(Nil)
    _ -> Error(map_cause(problem, Database))
  }
}

fn refuse_insert(connection) {
  case affected(query("COPY c FROM STDIN"), connection) {
    Error(problem) -> check_copy(problem)
    Ok(_) -> unexpected("A query executed COPY FROM")
  }
}

fn check_copy(problem: Error(PostgresError)) {
  case get_cause(problem).reason {
    CopyStatementRefused(0) -> Ok(Nil)
    _ -> Error(map_cause(problem, Database))
  }
}

fn unexpected(message) {
  Error(Failed(message, Unexpected(message)))
}

fn notify(port, listener) {
  let messages = new_subject()
  use _subscription <- try(
    listen(listener, "query_jobs", messages) |> map_error(inspect),
  )
  // A synchronous listener has already confirmed LISTEN when this call returns.
  send_job(port, messages)
}

fn send_job(port, messages) {
  use Nil <- try(
    run_session(port, fn(connection) {
      run_sql("NOTIFY query_jobs, 'done'", connection) |> map_error(inspect)
    }),
  )
  case receive(messages, 2000) {
    Ok(NotificationArrived(channel, payload, _pid)) -> Ok(#(channel, payload))
    other -> Error("Expected a notification: " <> inspect(other))
  }
}

fn read_copy_refusal(sql, connection) {
  case affected(query(sql), connection) {
    Error(problem) -> Ok(get_cause(problem).reason)
    Ok(_) -> Error("A query executed a COPY statement")
  }
}

fn create_table(connection) {
  run_sql("CREATE TEMP TABLE c (x int)", connection) |> map_error(inspect)
}
