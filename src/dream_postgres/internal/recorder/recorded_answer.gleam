//// The answer that the recorder gives from a recording: the entry that fits a
//// request, and the result that it records.

import dream_postgres/codec.{field_to_hidden, hidden_to_field}
import dream_postgres/error.{type Reason, RequestNotMatched, RequestNotRecorded}
import dream_postgres/interceptor.{
  type Interceptor, type Outcome, type Request, CopyFrom, CopyTo, Request, Sql,
  Statement, hidden_to_row_feed, row_feed_to_hidden,
}
import dream_postgres/internal/copy/executor.{field_cell, serialize_row_fields}
import dream_postgres/internal/copy/request.{type RowFeed}
import dream_postgres/internal/query/definition.{
  type Value, get_written_as, serialize_values,
}
import dream_postgres/internal/query/runner.{intercept}
import dream_postgres/internal/recorder/recorder_state.{type State, State}
import dream_postgres/internal/recorder/written_entry.{
  get_recorded_sql, recorded_outcome, run_row_feed,
}
import dream_postgres/internal/secrets.{type Secrets}
import dream_postgres/raw.{type TypeDescription}
import dream_postgres/recording.{
  type RecordedEntry, type RecordedFailure, type RecordedRequest,
  RecordedCopyFrom, RecordedCopyTo, RecordedSql, RecordedStatement,
  WrittenParameters, WrittenRows,
}
import gleam/dict.{from_list, get}
import gleam/erlang/process.{new_subject, receive, send}
import gleam/list.{map2, try_map, zip}
import gleam/option.{None, Some, or}
import gleam/result.{map_error, replace, try, unwrap}

// Runs the interceptors of the recorder on its copy of the request, with
// `outcome` at the end of the chain. Gives the request that reached the
// end, or the copy when an interceptor answered by itself, and the
// outcome that the interceptors made.
pub fn get_intercepted_copy(
  interceptors: List(Interceptor),
  request: Request,
  outcome: Outcome,
) -> #(Request, Outcome) {
  let reached_end = new_subject()
  let changed_outcome =
    intercept(interceptors, request, fn(final_request) {
      send(reached_end, final_request)
      outcome
    })
  let final_request = receive(reached_end, 0) |> unwrap(request)
  #(final_request, changed_outcome)
}

// Answers a request with the next entry of the recording, when the key of
// the request is the key of the entry. A request that the entry does not
// answer leaves the recording as it was.
pub fn take(
  state: State,
  request: Request,
  secrets: Secrets,
) -> #(Outcome, State) {
  let sql = secrets.apply_text_replacements(secrets, request.sql)
  case state.waiting {
    [] -> #(Error(RequestNotRecorded(sql:)), state)
    [entry, ..rest] ->
      answered(
        state,
        entry,
        rest,
        create_answer_of_entry(state, entry, Request(..request, sql:)),
      )
  }
}

fn answered(
  state: State,
  entry: RecordedEntry,
  rest: List(RecordedEntry),
  answer: Result(Outcome, Reason),
) -> #(Outcome, State) {
  case answer {
    Ok(outcome) -> #(outcome, given(state, entry, rest))
    Error(reason) -> #(Error(reason), state)
  }
}

// The saved outcome of the entry, or why the entry does not answer the
// request: its key is another, or its values cannot be written with the
// recorded types, as a live run could not write them.
fn create_answer_of_entry(
  state: State,
  entry: RecordedEntry,
  request: Request,
) -> Result(Outcome, Reason) {
  let recorded_sql = get_recorded_sql(entry.request)
  let not_matched = RequestNotMatched(recorded_sql:, sql: request.sql)
  use written <- try(
    apply_recorded_values(request, entry.request)
    |> map_error(fn(reason) {
      case request.sql == recorded_sql {
        True -> reason
        False -> not_matched
      }
    }),
  )
  let outcome = recorded_outcome(entry.request)
  let #(final_request, _changed_outcome) =
    get_intercepted_copy(state.interceptors, written, outcome)
  case state.key(final_request) == entry.key {
    True -> Ok(outcome)
    False -> Error(not_matched)
  }
}

// The state after an entry answered: a failed answer fails the
// transaction, and the first failure is what it failed with. An answer
// that succeeded means no transaction is failed.
fn given(
  state: State,
  entry: RecordedEntry,
  rest: List(RecordedEntry),
) -> State {
  case create_entry_failure(entry.request) {
    Ok(Nil) -> State(..state, waiting: rest, aborted_by: None)
    Error(failure) ->
      State(
        ..state,
        waiting: rest,
        aborted_by: or(state.aborted_by, Some(failure.server_error)),
      )
  }
}

fn create_entry_failure(
  request: RecordedRequest,
) -> Result(Nil, RecordedFailure) {
  case request {
    RecordedStatement(outcome:, ..) -> replace(outcome, Nil)
    RecordedSql(outcome:, ..) -> replace(outcome, Nil)
    RecordedCopyFrom(outcome:, ..) -> replace(outcome, Nil)
    RecordedCopyTo(outcome:, ..) -> replace(outcome, Nil)
  }
}

// The request with its values written with the recorded types, as the
// live run wrote them.
fn apply_recorded_values(
  request: Request,
  recorded: RecordedRequest,
) -> Result(Request, Reason) {
  case request.kind {
    CopyFrom(table:, columns:, rows:) ->
      apply_recorded_rows(row_feed_to_hidden(rows), columns, recorded)
      |> result.map(fn(rows) {
        Request(
          ..request,
          kind: CopyFrom(table:, columns:, rows: hidden_to_row_feed(rows)),
        )
      })
    Statement | Sql | CopyTo ->
      request.parameters
      |> list.map(field_to_hidden)
      |> apply_recorded_parameters(recorded)
      |> result.map(list.map(_, hidden_to_field))
      |> result.map(fn(parameters) { Request(..request, parameters:) })
  }
}

fn apply_recorded_parameters(
  values: List(Value),
  recorded: RecordedRequest,
) -> Result(List(Value), Reason) {
  case recorded {
    RecordedStatement(
      parameters: Some(WrittenParameters(types: parameter_types, ..)),
      types:,
      ..,
    ) ->
      serialize_values(values, parameter_types, get_lookup_of(types))
      |> result.map(fn(written) {
        zip(values, parameter_types)
        |> map2(written.values, fn(pair, cell) {
          get_written_as(pair.0, pair.1, cell)
        })
      })
    RecordedStatement(parameters: None, ..)
    | RecordedSql(..)
    | RecordedCopyFrom(..)
    | RecordedCopyTo(..) -> Ok(values)
  }
}

fn apply_recorded_rows(
  rows: RowFeed,
  columns: List(String),
  recorded: RecordedRequest,
) -> Result(RowFeed, Reason) {
  case recorded {
    RecordedCopyFrom(
      rows: Some(WrittenRows(types: column_types, ..)),
      types:,
      ..,
    ) ->
      run_row_feed(rows, [])
      |> try_map(fn(values) {
        serialize_row_fields(
          values,
          column_types,
          get_lookup_of(types),
          columns,
        )
        |> result.map(fn(fields) {
          zip(values, column_types)
          |> map2(fields, fn(pair, field) {
            get_written_as(pair.0, pair.1, field_cell(field))
          })
        })
      })
      |> result.map(request.feed(_, fn(values) { values }))
    RecordedCopyFrom(rows: None, ..)
    | RecordedStatement(..)
    | RecordedSql(..)
    | RecordedCopyTo(..) -> Ok(rows)
  }
}

fn get_lookup_of(
  types: List(TypeDescription),
) -> fn(Int) -> Result(TypeDescription, Nil) {
  let by_id =
    types
    |> list.map(fn(type_description) {
      #(type_description.id, type_description)
    })
    |> from_list
  get(by_id, _)
}
