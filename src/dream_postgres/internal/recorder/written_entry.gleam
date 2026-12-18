//// The entry that the recorder writes for a request that went to the server:
//// its SQL, its parameters, its rows and its ending.

import dream_postgres/codec.{field_to_hidden, hidden_to_field}
import dream_postgres/error.{type Reason}
import dream_postgres/interceptor.{
  type Outcome, type Request, CopyFrom, CopyFromAnswer, CopyTo, CopyToAnswer,
  Request, Sql, SqlAnswer, Statement, StatementAnswer, copy_rows_to_hidden,
  hidden_to_copy_rows, hidden_to_row_feed, row_feed_to_hidden,
}
import dream_postgres/internal/copy/request.{
  type CopyRows, type RowFeed, RecordedRows, copy_rows, on_recorded,
  rows_watchers,
}
import dream_postgres/internal/query/definition.{
  type Value, type WriteEvent, SecretWritten, TypeChecked, TypeLookedUp, Written,
}
import dream_postgres/internal/recorder/recorder_state.{
  type WriteSeen, WriteSeen,
}
import dream_postgres/internal/secrets.{type Secrets}
import dream_postgres/raw.{
  type Cell, type CommandResult, type StatementDescription, type TypeDescription,
  CommandResult,
}
import dream_postgres/recording.{
  type RecordedFailure, type RecordedRequest, type WrittenParameter,
  type WrittenParameters, type WrittenRows, RecordedCopyFrom, RecordedCopyTo,
  RecordedSql, RecordedStatement, RecordedStream, SecretCell, StatementReply,
  WrittenParameters, WrittenRows,
}
import gleam/dict
import gleam/erlang/process.{type Subject}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result

pub fn watched_request(request: Request, seen: Subject(WriteSeen)) -> Request {
  case request.kind {
    CopyFrom(table:, columns:, rows:) ->
      Request(
        ..request,
        kind: CopyFrom(
          table:,
          columns:,
          rows: hidden_to_row_feed(
            request.map_rows(row_feed_to_hidden(rows), fn(row_number, values) {
              watched_values(values, row_number, seen)
            }),
          ),
        ),
      )
    Statement | Sql | CopyTo ->
      Request(
        ..request,
        parameters: request.parameters
          |> list.map(field_to_hidden)
          |> watched_values(0, seen)
          |> list.map(hidden_to_field),
      )
  }
}

fn watched_values(
  values: List(Value),
  row_number: Int,
  seen: Subject(WriteSeen),
) -> List(Value) {
  list.index_map(values, fn(value, position) {
    definition.watch(value, fn(event) {
      process.send(seen, WriteSeen(row_number:, position:, event:))
    })
  })
}

pub fn receive_all(
  seen: Subject(WriteSeen),
  received: List(WriteSeen),
) -> List(WriteSeen) {
  case process.receive(seen, 0) {
    Ok(write_seen) -> receive_all(seen, [write_seen, ..received])
    Error(Nil) -> list.reverse(received)
  }
}

// The request with each value that was written set to what it was
// written as.
pub fn written_request(request: Request, events: List(WriteSeen)) -> Request {
  case request.kind {
    CopyFrom(table:, columns:, rows:) ->
      Request(
        ..request,
        kind: CopyFrom(
          table:,
          columns:,
          rows: hidden_to_row_feed(
            feed_rows(row_feed_to_hidden(rows), [])
            |> list.index_map(fn(values, row_number) {
              written_values(values, events, row_number)
            })
            |> request.feed(fn(values) { values }),
          ),
        ),
      )
    Statement | Sql | CopyTo ->
      Request(
        ..request,
        parameters: request.parameters
          |> list.map(field_to_hidden)
          |> written_values(events, 0)
          |> list.map(hidden_to_field),
      )
  }
}

fn written_values(
  values: List(Value),
  events: List(WriteSeen),
  row_number: Int,
) -> List(Value) {
  list.index_map(values, fn(value, position) {
    let seen_here =
      events
      |> list.filter(fn(seen) {
        seen.row_number == row_number && seen.position == position
      })
      |> list.map(fn(seen) { seen.event })
    written_value(
      value,
      list.filter_map(seen_here, checked_type) |> list.first,
      list.filter_map(seen_here, write_of) |> list.first,
    )
  })
}

fn written_value(
  value: Value,
  checked: Result(TypeDescription, Nil),
  write: Result(WriteEvent, Nil),
) -> Value {
  case checked, write {
    Ok(type_description), Ok(Written(cell:)) ->
      definition.written_as(value, type_description, cell)
    Ok(type_description), Ok(SecretWritten(..)) ->
      definition.written_secret(value, type_description)
    Ok(_), Ok(TypeChecked(..))
    | Ok(_), Ok(TypeLookedUp(..))
    | Ok(_), Error(Nil)
    | Error(Nil), _
    -> value
  }
}

fn checked_type(event: WriteEvent) -> Result(TypeDescription, Nil) {
  case event {
    TypeChecked(type_description:) -> Ok(type_description)
    TypeLookedUp(..) | Written(..) | SecretWritten(..) -> Error(Nil)
  }
}

fn write_of(event: WriteEvent) -> Result(WriteEvent, Nil) {
  case event {
    Written(..) | SecretWritten(..) -> Ok(event)
    TypeChecked(..) | TypeLookedUp(..) -> Error(Nil)
  }
}

// Every type that the writes and the answer needed, each one time, in the
// order of their IDs.
pub fn every_type(
  events: List(WriteSeen),
  answer_types: List(TypeDescription),
) -> List(TypeDescription) {
  events
  |> list.filter_map(fn(seen) { event_type(seen.event) })
  |> list.append(answer_types)
  |> list.map(fn(type_description) { #(type_description.id, type_description) })
  |> dict.from_list
  |> dict.values
  |> list.sort(fn(left, right) { int.compare(left.id, right.id) })
}

fn event_type(event: WriteEvent) -> Result(TypeDescription, Nil) {
  case event {
    TypeChecked(type_description:) | TypeLookedUp(type_description:) ->
      Ok(type_description)
    Written(..) | SecretWritten(..) -> Error(Nil)
  }
}

pub fn feed_rows(rows: RowFeed, read: List(List(Value))) -> List(List(Value)) {
  case request.next_row(rows) {
    Some(#(values, rest)) -> feed_rows(rest, [values, ..read])
    None -> list.reverse(read)
  }
}

pub fn secret_free_outcome(
  secrets: Secrets,
  outcome: Outcome,
) -> Result(Outcome, Reason) {
  case outcome {
    Ok(StatementAnswer(description:, types:, result:)) ->
      secrets.replace_columns(secrets, description, types, result.rows)
      |> result.map(fn(rows) {
        Ok(StatementAnswer(
          description:,
          types:,
          result: CommandResult(..result, rows:),
        ))
      })
    Ok(CopyToAnswer(description:, types:, rows:)) ->
      secret_free_copy_to(
        secrets,
        outcome,
        description,
        types,
        copy_rows_to_hidden(rows),
      )
    Ok(SqlAnswer(..)) | Ok(CopyFromAnswer(..)) | Error(_) -> Ok(outcome)
  }
}

fn secret_free_copy_to(
  secrets: Secrets,
  outcome: Outcome,
  description: StatementDescription(String),
  types: List(TypeDescription),
  rows: CopyRows,
) -> Result(Outcome, Reason) {
  on_recorded(
    rows,
    fn(recorded, ending) {
      secret_free_recording(secrets, description, types, rows, recorded, ending)
    },
    Ok(outcome),
  )
}

fn secret_free_recording(
  secrets: Secrets,
  description: StatementDescription(String),
  types: List(TypeDescription),
  rows: CopyRows,
  recorded: List(List(Cell)),
  ending: Result(Nil, Reason),
) -> Result(Outcome, Reason) {
  secrets.replace_columns(secrets, description, types, recorded)
  |> result.map(fn(replaced) {
    Ok(CopyToAnswer(
      description:,
      types:,
      rows: hidden_to_copy_rows(recorded_copy_rows(replaced, ending, rows)),
    ))
  })
}

fn recorded_copy_rows(
  recorded: List(List(Cell)),
  ending: Result(Nil, Reason),
  rows: CopyRows,
) -> CopyRows {
  copy_rows(RecordedRows(rows: recorded, ending:), rows_watchers(rows))
}

pub fn recorded_request(
  request: Request,
  outcome: Outcome,
  types: List(TypeDescription),
) -> Option(RecordedRequest) {
  case request.kind, outcome {
    Statement, Ok(StatementAnswer(description:, result:, ..)) ->
      Some(recorded_statement(request, types, description, result))
    Sql, Ok(SqlAnswer(results:)) ->
      Some(RecordedSql(sql: request.sql, outcome: Ok(results)))
    CopyFrom(rows:, ..), Ok(CopyFromAnswer(count:)) ->
      Some(RecordedCopyFrom(
        sql: request.sql,
        rows: written_rows(row_feed_to_hidden(rows)),
        types:,
        outcome: Ok(count),
      ))
    CopyTo, Ok(CopyToAnswer(description:, rows:, ..)) ->
      recorded_copy_to_request(
        request,
        types,
        description,
        copy_rows_to_hidden(rows),
      )
    // An answer of another kind than the request: it is not one that
    // PostgreSQL gave, so it is not saved.
    Statement, Ok(_) | Sql, Ok(_) | CopyFrom(..), Ok(_) | CopyTo, Ok(_) -> None
    Statement, Error(reason)
    | Sql, Error(reason)
    | CopyFrom(..), Error(reason)
    | CopyTo, Error(reason)
    ->
      recording.recorded_failure(reason)
      |> option.map(failed_request(request, _, types))
  }
}

fn recorded_copy_to_request(
  request: Request,
  types: List(TypeDescription),
  description: StatementDescription(String),
  rows: CopyRows,
) -> Option(RecordedRequest) {
  on_recorded(
    rows,
    fn(recorded, ending) {
      recorded_copy_to(request, types, description, recorded, ending)
    },
    None,
  )
}

fn recorded_statement(
  request: Request,
  types: List(TypeDescription),
  description: StatementDescription(String),
  result: CommandResult,
) -> RecordedRequest {
  RecordedStatement(
    sql: request.sql,
    parameters: request.parameters
      |> list.map(field_to_hidden)
      |> written_parameters,
    types:,
    outcome: Ok(StatementReply(description:, result:)),
  )
}

fn recorded_copy_to(
  request: Request,
  types: List(TypeDescription),
  description: StatementDescription(String),
  rows: List(List(Cell)),
  ending: Result(Nil, Reason),
) -> Option(RecordedRequest) {
  recorded_ending(ending)
  |> option.map(fn(recorded_end) {
    RecordedCopyTo(
      sql: request.sql,
      types:,
      outcome: Ok(RecordedStream(description:, rows:, ending: recorded_end)),
    )
  })
}

fn failed_request(
  request: Request,
  failure: RecordedFailure,
  types: List(TypeDescription),
) -> RecordedRequest {
  case request.kind {
    Statement ->
      RecordedStatement(
        sql: request.sql,
        parameters: request.parameters
          |> list.map(field_to_hidden)
          |> written_parameters,
        types:,
        outcome: Error(failure),
      )
    Sql -> RecordedSql(sql: request.sql, outcome: Error(failure))
    CopyFrom(rows:, ..) ->
      RecordedCopyFrom(
        sql: request.sql,
        rows: written_rows(row_feed_to_hidden(rows)),
        types:,
        outcome: Error(failure),
      )
    CopyTo -> RecordedCopyTo(sql: request.sql, types:, outcome: Error(failure))
  }
}

fn recorded_ending(
  ending: Result(Nil, Reason),
) -> Option(Result(Nil, RecordedFailure)) {
  case ending {
    Ok(Nil) -> Some(Ok(Nil))
    Error(reason) -> recording.recorded_failure(reason) |> option.map(Error)
  }
}

// The parameters as written, when each one was written. A secret
// parameter is kept as its codec, with no cell.
fn written_parameters(values: List(Value)) -> Option(WrittenParameters) {
  values
  |> list.try_map(fn(value) {
    case definition.written(value) {
      Some(definition.WrittenCell(type_description:, cell:)) ->
        Ok(#(type_description, recording.WrittenCell(cell:)))
      Some(definition.WrittenSecret(type_description:)) ->
        Ok(#(type_description, SecretCell(codec: definition.codec_name(value))))
      None -> Error(Nil)
    }
  })
  |> result.map(fn(written: List(#(TypeDescription, WrittenParameter))) {
    let #(types, parameters) = list.unzip(written)
    WrittenParameters(types:, parameters:)
  })
  |> option.from_result
}

// The rows as written, when each field of each row was written. A field
// of a `copy_from` row is never secret: `codec.field` makes it.
fn written_rows(rows: RowFeed) -> Option(WrittenRows) {
  feed_rows(rows, [])
  |> list.try_map(fn(values) {
    list.try_map(values, fn(value) {
      case definition.written(value) {
        Some(definition.WrittenCell(type_description:, cell:)) ->
          Ok(#(type_description, cell))
        Some(definition.WrittenSecret(..)) | None -> Error(Nil)
      }
    })
  })
  |> result.map(fn(written) {
    WrittenRows(
      types: written
        |> list.first
        |> result.map(fn(row) { list.map(row, fn(field) { field.0 }) })
        |> result.unwrap([]),
      rows: list.map(written, list.map(_, fn(field) { field.1 })),
    )
  })
  |> option.from_result
}

pub fn recorded_sql(request: RecordedRequest) -> String {
  case request {
    RecordedStatement(sql:, ..)
    | RecordedSql(sql:, ..)
    | RecordedCopyFrom(sql:, ..)
    | RecordedCopyTo(sql:, ..) -> sql
  }
}

pub fn recorded_outcome(recorded: RecordedRequest) -> Outcome {
  case recorded {
    RecordedStatement(types:, outcome:, ..) ->
      outcome
      |> result.map(fn(reply) {
        StatementAnswer(
          description: reply.description,
          types:,
          result: reply.result,
        )
      })
      |> result.map_error(recording.get_failure_reason)
    RecordedSql(outcome:, ..) ->
      outcome
      |> result.map(SqlAnswer)
      |> result.map_error(recording.get_failure_reason)
    RecordedCopyFrom(outcome:, ..) ->
      outcome
      |> result.map(CopyFromAnswer)
      |> result.map_error(recording.get_failure_reason)
    RecordedCopyTo(types:, outcome:, ..) ->
      outcome
      |> result.map(fn(stream) {
        CopyToAnswer(
          description: stream.description,
          types:,
          rows: hidden_to_copy_rows(
            copy_rows(
              RecordedRows(
                rows: stream.rows,
                ending: result.map_error(
                  stream.ending,
                  recording.get_failure_reason,
                ),
              ),
              [],
            ),
          ),
        )
      })
      |> result.map_error(recording.get_failure_reason)
  }
}
