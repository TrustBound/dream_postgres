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
  type CopyRows, type RowFeed, RecordedRows, copy_rows, get_rows_watchers,
  on_recorded,
}
import dream_postgres/internal/query/definition.{
  type Value, type WriteEvent, SecretWritten, TypeChecked, TypeLookedUp, Written,
  WrittenSecret, format_codec_name, get_written_as, get_written_secret, watch,
}
import dream_postgres/internal/recorder/recorder_state.{
  type WriteSeen, WriteSeen,
}
import dream_postgres/internal/recorder/secrets.{type Secrets}
import dream_postgres/raw.{
  type Cell, type CommandResult, type StatementDescription, type TypeDescription,
  CommandResult,
}
import dream_postgres/recording.{
  type RecordedFailure, type RecordedRequest, type WrittenParameter,
  type WrittenParameters, type WrittenRows, RecordedCopyFrom, RecordedCopyTo,
  RecordedSql, RecordedStatement, RecordedStream, SecretCell, StatementReply,
  WrittenParameters, WrittenRows, get_failure_reason, get_recorded_failure,
}
import gleam/dict.{from_list}
import gleam/erlang/process.{type Subject, receive, send}
import gleam/int.{compare}
import gleam/list.{
  append, filter, filter_map, first, index_map, reverse, sort, try_map, unzip,
}
import gleam/option.{type Option, None, Some, from_result}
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
            request.get_map_rows(
              row_feed_to_hidden(rows),
              fn(row_number, values) {
                get_watched_values(values, row_number, seen)
              },
            ),
          ),
        ),
      )
    Statement | Sql | CopyTo ->
      Request(
        ..request,
        parameters: request.parameters
          |> list.map(field_to_hidden)
          |> get_watched_values(0, seen)
          |> list.map(hidden_to_field),
      )
  }
}

pub fn load_all(
  seen: Subject(WriteSeen),
  received: List(WriteSeen),
) -> List(WriteSeen) {
  case receive(seen, 0) {
    Ok(write_seen) -> load_all(seen, [write_seen, ..received])
    Error(Nil) -> reverse(received)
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
            run_row_feed(row_feed_to_hidden(rows), [])
            |> index_map(fn(values, row_number) {
              get_written_values(values, events, row_number)
            })
            |> request.feed(identity),
          ),
        ),
      )
    Statement | Sql | CopyTo ->
      Request(
        ..request,
        parameters: request.parameters
          |> list.map(field_to_hidden)
          |> get_written_values(events, 0)
          |> list.map(hidden_to_field),
      )
  }
}

// Every type that the writes and the answer needed, each one time, in the
// order of their IDs.
pub fn get_every_type(
  events: List(WriteSeen),
  answer_types: List(TypeDescription),
) -> List(TypeDescription) {
  events
  |> filter_map(fn(seen) { get_event_type(seen.event) })
  |> append(answer_types)
  |> list.map(get_type_entry)
  |> from_list
  |> dict.values
  |> sort(fn(left, right) { compare(left.id, right.id) })
}

pub fn run_row_feed(
  rows: RowFeed,
  read: List(List(Value)),
) -> List(List(Value)) {
  case request.get_next_row(rows) {
    Some(#(values, rest)) -> run_row_feed(rest, [values, ..read])
    None -> reverse(read)
  }
}

pub fn create_secret_free_outcome(
  secrets: Secrets,
  outcome: Outcome,
) -> Result(Outcome, Reason) {
  case outcome {
    Ok(StatementAnswer(description:, types:, result:)) ->
      secrets.apply_column_replacements(
        secrets,
        description,
        types,
        result.rows,
      )
      |> result.map(fn(rows) {
        Ok(StatementAnswer(
          description:,
          types:,
          result: CommandResult(..result, rows:),
        ))
      })
    Ok(CopyToAnswer(description:, types:, rows:)) ->
      get_secret_free_copy_to(
        secrets,
        outcome,
        description,
        types,
        copy_rows_to_hidden(rows),
      )
    Ok(SqlAnswer(..)) | Ok(CopyFromAnswer(..)) | Error(_) -> Ok(outcome)
  }
}

pub fn get_recorded_request(
  request: Request,
  outcome: Outcome,
  types: List(TypeDescription),
) -> Option(RecordedRequest) {
  case request.kind, outcome {
    Statement, Ok(StatementAnswer(description:, result:, ..)) ->
      Some(get_recorded_statement(request, types, description, result))
    Sql, Ok(SqlAnswer(results:)) ->
      Some(RecordedSql(sql: request.sql, outcome: Ok(results)))
    CopyFrom(rows:, ..), Ok(CopyFromAnswer(count:)) ->
      Some(RecordedCopyFrom(
        sql: request.sql,
        rows: get_written_rows(row_feed_to_hidden(rows)),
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
      get_recorded_failure(reason)
      |> option.map(create_failed_request(request, _, types))
  }
}

pub fn get_recorded_sql(request: RecordedRequest) -> String {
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
      |> result.map_error(get_failure_reason)
    RecordedSql(outcome:, ..) ->
      outcome
      |> result.map(SqlAnswer)
      |> result.map_error(get_failure_reason)
    RecordedCopyFrom(outcome:, ..) ->
      outcome
      |> result.map(CopyFromAnswer)
      |> result.map_error(get_failure_reason)
    RecordedCopyTo(types:, outcome:, ..) ->
      outcome
      |> result.map(create_recorded_answer(_, types, get_failure_reason))
      |> result.map_error(get_failure_reason)
  }
}

fn get_watched_values(
  values: List(Value),
  row_number: Int,
  seen: Subject(WriteSeen),
) -> List(Value) {
  index_map(values, fn(value, position) {
    watch(value, fn(event) {
      send(seen, WriteSeen(row_number:, position:, event:))
    })
  })
}

fn get_written_values(
  values: List(Value),
  events: List(WriteSeen),
  row_number: Int,
) -> List(Value) {
  index_map(values, fn(value, position) {
    get_value_events(value, position, events, row_number)
  })
}

fn get_written_value(
  value: Value,
  checked: Result(TypeDescription, Nil),
  write: Result(WriteEvent, Nil),
) -> Value {
  case checked, write {
    Ok(type_description), Ok(Written(cell:)) ->
      get_written_as(value, type_description, cell)
    Ok(type_description), Ok(SecretWritten(..)) ->
      get_written_secret(value, type_description)
    Ok(_), Ok(TypeChecked(..))
    | Ok(_), Ok(TypeLookedUp(..))
    | Ok(_), Error(Nil)
    | Error(Nil), _
    -> value
  }
}

fn get_checked_type(event: WriteEvent) -> Result(TypeDescription, Nil) {
  case event {
    TypeChecked(type_description:) -> Ok(type_description)
    TypeLookedUp(..) | Written(..) | SecretWritten(..) -> Error(Nil)
  }
}

fn serialize_of(event: WriteEvent) -> Result(WriteEvent, Nil) {
  case event {
    Written(..) | SecretWritten(..) -> Ok(event)
    TypeChecked(..) | TypeLookedUp(..) -> Error(Nil)
  }
}

fn get_event_type(event: WriteEvent) -> Result(TypeDescription, Nil) {
  case event {
    TypeChecked(type_description:) | TypeLookedUp(type_description:) ->
      Ok(type_description)
    Written(..) | SecretWritten(..) -> Error(Nil)
  }
}

fn get_secret_free_copy_to(
  secrets: Secrets,
  outcome: Outcome,
  description: StatementDescription(String),
  types: List(TypeDescription),
  rows: CopyRows,
) -> Result(Outcome, Reason) {
  on_recorded(
    rows,
    fn(recorded, ending) {
      get_secret_free_recording(
        secrets,
        description,
        types,
        rows,
        recorded,
        ending,
      )
    },
    Ok(outcome),
  )
}

fn get_secret_free_recording(
  secrets: Secrets,
  description: StatementDescription(String),
  types: List(TypeDescription),
  rows: CopyRows,
  recorded: List(List(Cell)),
  ending: Result(Nil, Reason),
) -> Result(Outcome, Reason) {
  secrets.apply_column_replacements(secrets, description, types, recorded)
  |> result.map(create_replaced_answer(_, ending, rows, description, types))
}

fn get_recorded_copy_rows(
  recorded: List(List(Cell)),
  ending: Result(Nil, Reason),
  rows: CopyRows,
) -> CopyRows {
  copy_rows(RecordedRows(rows: recorded, ending:), get_rows_watchers(rows))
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
      get_recorded_copy_to(request, types, description, recorded, ending)
    },
    None,
  )
}

fn get_recorded_statement(
  request: Request,
  types: List(TypeDescription),
  description: StatementDescription(String),
  result: CommandResult,
) -> RecordedRequest {
  RecordedStatement(
    sql: request.sql,
    parameters: request.parameters
      |> list.map(field_to_hidden)
      |> get_written_parameters,
    types:,
    outcome: Ok(StatementReply(description:, result:)),
  )
}

fn get_recorded_copy_to(
  request: Request,
  types: List(TypeDescription),
  description: StatementDescription(String),
  rows: List(List(Cell)),
  ending: Result(Nil, Reason),
) -> Option(RecordedRequest) {
  create_recorded_ending(ending)
  |> option.map(fn(recorded_end) {
    RecordedCopyTo(
      sql: request.sql,
      types:,
      outcome: Ok(RecordedStream(description:, rows:, ending: recorded_end)),
    )
  })
}

fn create_failed_request(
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
          |> get_written_parameters,
        types:,
        outcome: Error(failure),
      )
    Sql -> RecordedSql(sql: request.sql, outcome: Error(failure))
    CopyFrom(rows:, ..) ->
      RecordedCopyFrom(
        sql: request.sql,
        rows: get_written_rows(row_feed_to_hidden(rows)),
        types:,
        outcome: Error(failure),
      )
    CopyTo -> RecordedCopyTo(sql: request.sql, types:, outcome: Error(failure))
  }
}

fn create_recorded_ending(
  ending: Result(Nil, Reason),
) -> Option(Result(Nil, RecordedFailure)) {
  case ending {
    Ok(Nil) -> Some(Ok(Nil))
    Error(reason) -> get_recorded_failure(reason) |> option.map(Error)
  }
}

// The parameters as written, when each one was written. A secret
// parameter is kept as its codec, with no cell.
fn get_written_parameters(values: List(Value)) -> Option(WrittenParameters) {
  values
  |> try_map(get_written_parameter)
  |> result.map(create_written_parameters)
  |> from_result
}

// The rows as written, when each field of each row was written. A field
// of a `copy_from` row is never secret: `codec.field` makes it.
fn get_written_rows(rows: RowFeed) -> Option(WrittenRows) {
  run_row_feed(rows, [])
  |> try_map(fn(values) { try_map(values, get_written_field) })
  |> result.map(create_written_rows)
  |> from_result
}

fn identity(values) {
  values
}

fn get_type_entry(type_description: TypeDescription) {
  #(type_description.id, type_description)
}

fn create_recorded_answer(
  stream: recording.RecordedStream,
  types,
  get_failure_reason,
) {
  CopyToAnswer(
    description: stream.description,
    types:,
    rows: hidden_to_copy_rows(
      copy_rows(
        RecordedRows(
          rows: stream.rows,
          ending: result.map_error(stream.ending, get_failure_reason),
        ),
        [],
      ),
    ),
  )
}

fn is_current_value(seen: WriteSeen, row_number, position) -> Bool {
  seen.row_number == row_number && seen.position == position
}

fn get_event(seen: WriteSeen) {
  seen.event
}

fn get_value_events(value, position, events, row_number) {
  let seen_here =
    events
    |> filter(is_current_value(_, row_number, position))
    |> list.map(get_event)
  get_written_value(
    value,
    filter_map(seen_here, get_checked_type) |> first,
    filter_map(seen_here, serialize_of) |> first,
  )
}

fn create_replaced_answer(replaced, ending, rows, description, types) {
  Ok(CopyToAnswer(
    description:,
    types:,
    rows: hidden_to_copy_rows(get_recorded_copy_rows(replaced, ending, rows)),
  ))
}

fn get_written_parameter(value) {
  case definition.written(value) {
    Some(definition.WrittenCell(type_description:, cell:)) ->
      Ok(#(type_description, recording.WrittenCell(cell:)))
    Some(WrittenSecret(type_description:)) ->
      Ok(#(type_description, SecretCell(codec: format_codec_name(value))))
    None -> Error(Nil)
  }
}

fn create_written_parameters(
  written: List(#(TypeDescription, WrittenParameter)),
) {
  let #(types, parameters) = unzip(written)
  WrittenParameters(types:, parameters:)
}

fn get_written_field(value) {
  case definition.written(value) {
    Some(definition.WrittenCell(type_description:, cell:)) ->
      Ok(#(type_description, cell))
    Some(WrittenSecret(..)) | None -> Error(Nil)
  }
}

fn get_field_type(field: #(TypeDescription, Cell)) {
  field.0
}

fn get_written_cell(field: #(TypeDescription, Cell)) {
  field.1
}

fn create_written_rows(written) {
  WrittenRows(
    types: written
      |> first
      |> result.map(fn(row) { list.map(row, get_field_type) })
      |> result.unwrap([]),
    rows: list.map(written, list.map(_, get_written_cell)),
  )
}
