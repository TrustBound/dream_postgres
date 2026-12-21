//// The request and answer forms of a COPY, so that a COPY goes through
//// the interceptors like a query: the table, the columns and the rows of
//// a `copy_from`, and the rows that a `copy_to` reads.
////
//// The rows of a `copy_to` are not in memory: the answer says where they
//// come from, and the reader of the COPY folds over them one at a time.
//// An interceptor that must see each row adds a watcher.

import dream_postgres/error.{type Reason}
import dream_postgres/internal/copy/binary_format.{serialize_identifier}
import dream_postgres/internal/driver/connection/call.{type Connection}
import dream_postgres/internal/query/definition.{type Value}
import dream_postgres/internal/query/query_end.{type QueryEnd}
import dream_postgres/internal/recorder/secrets.{type Secrets}
import dream_postgres/raw.{type Cell}
import gleam/list.{append}
import gleam/option.{type Option, None, Some, map}

/// The table that a `copy_from` stores its rows in.
pub opaque type Table {
  /// A table found through the search path.
  Table(name: String)
  /// A table in a named schema.
  TableInSchema(schema: String, name: String)
}

/// The rows of a `copy_from`, each made from a row of the app when it is
/// needed. A feed can be read more than one time: each read makes the
/// rows again from the start.
pub opaque type RowFeed {
  RowFeed(next: fn() -> Option(#(List(Value), RowFeed)))
}

/// The rows of the answer to a `copy_to`: where they come from, and the
/// watchers that see each of them.
pub opaque type CopyRows {
  CopyRows(source: RowSource, watchers: List(RowWatcher))
}

/// Where the rows of a `copy_to` come from.
pub type RowSource {
  /// A binary `COPY (sql) TO STDOUT` on the connection, which starts when
  /// the reader of the COPY is checked. It must end by `query_end`, the
  /// end of the `copy_to` that started when its query was prepared.
  /// `host` and `port` name the server in errors.
  DatabaseRows(
    connection: Connection(String),
    sql: String,
    name: Option(String),
    query_end: QueryEnd,
    host: String,
    port: Int,
    /// The secrets of the config, for the text of the span of the COPY.
    secrets: Secrets,
  )
  /// Rows that are known already, such as the rows of a recording, and how
  /// the stream of them ended.
  RecordedRows(rows: List(List(Cell)), ending: Result(Nil, Reason))
}

/// A watcher of the rows of a `copy_to`. `take` gets the cells of each row
/// before the row is read, and gives the watcher for the next row.
/// `finish` gets how the stream ended. An error of `finish` is the error
/// of the COPY, when the COPY itself did not fail.
pub type RowWatcher {
  RowWatcher(
    take: fn(List(Cell)) -> RowWatcher,
    finish: fn(Result(Nil, Reason)) -> Result(Nil, Reason),
  )
}

/// A table found through the search path. The name is one identifier: a
/// dot in it is part of the name.
pub fn table(name: String) -> Table {
  Table(name:)
}

/// A table in the schema. Each part is quoted on its own.
pub fn create_table_in_schema(schema: String, name: String) -> Table {
  TableInSchema(schema:, name:)
}

/// The name of the table, without its schema.
pub fn get_name_from_table(table: Table) -> String {
  case table {
    Table(name:) -> name
    TableInSchema(name:, ..) -> name
  }
}

/// The schema of the table, or `None` for a table found through the
/// search path.
pub fn get_schema(table: Table) -> Option(String) {
  case table {
    Table(..) -> None
    TableInSchema(schema:, ..) -> Some(schema)
  }
}

/// The table as SQL, each part quoted as an identifier.
pub fn get_table_sql(table: Table) -> String {
  case table {
    Table(name:) -> serialize_identifier(name)
    TableInSchema(schema:, name:) ->
      serialize_identifier(schema) <> "." <> serialize_identifier(name)
  }
}

/// The feed of the rows, each written with `write`.
pub fn feed(rows: List(a), write: fn(a) -> List(Value)) -> RowFeed {
  RowFeed(next: fn() { get_next_feed_entry(rows, write) })
}

/// The fields of the next row and the feed of the rows after it, or
/// `None` after the last row.
pub fn get_next_row(feed: RowFeed) -> Option(#(List(Value), RowFeed)) {
  feed.next()
}

/// The feed with the fields of each row changed by `change`, which gets
/// the number of the row, from 0, and its fields.
pub fn get_map_rows(
  feed: RowFeed,
  change: fn(Int, List(Value)) -> List(Value),
) -> RowFeed {
  get_map_rows_from(feed, 0, change)
}

/// The rows that come from the source, with the watchers that see each
/// of them.
pub fn copy_rows(source: RowSource, watchers: List(RowWatcher)) -> CopyRows {
  CopyRows(source:, watchers:)
}

/// Where the rows come from.
pub fn rows_source(rows: CopyRows) -> RowSource {
  rows.source
}

/// The watchers of the rows, in the order they see each row.
pub fn get_rows_watchers(rows: CopyRows) -> List(RowWatcher) {
  rows.watchers
}

/// What `recorded` makes from the rows and the ending of a recording, or
/// `database` when the rows come from a database.
pub fn on_recorded(
  rows: CopyRows,
  recorded: fn(List(List(Cell)), Result(Nil, Reason)) -> a,
  database: a,
) -> a {
  case rows.source {
    RecordedRows(rows: recorded_rows, ending:) ->
      recorded(recorded_rows, ending)
    DatabaseRows(..) -> database
  }
}

/// The rows with one more watcher, after the watchers they have.
pub fn watch(rows: CopyRows, watcher: RowWatcher) -> CopyRows {
  CopyRows(..rows, watchers: append(rows.watchers, [watcher]))
}

/// The rows with the rows of a recording changed. The rows of a database
/// are read one at a time while they arrive, so they do not change.
pub fn get_change_recorded_rows(
  rows: CopyRows,
  change: fn(List(List(Cell))) -> List(List(Cell)),
) -> CopyRows {
  on_recorded(
    rows,
    fn(recorded, ending) {
      get_changed_recording(rows, change, recorded, ending)
    },
    rows,
  )
}

fn get_map_rows_from(
  feed: RowFeed,
  row_number: Int,
  change: fn(Int, List(Value)) -> List(Value),
) -> RowFeed {
  RowFeed(next: fn() { get_changed_feed_entry(feed, change, row_number) })
}

fn get_changed_recording(
  rows: CopyRows,
  change: fn(List(List(Cell))) -> List(List(Cell)),
  recorded: List(List(Cell)),
  ending: Result(Nil, Reason),
) -> CopyRows {
  CopyRows(..rows, source: RecordedRows(rows: change(recorded), ending:))
}

fn get_next_feed_entry(rows, write) {
  case rows {
    [] -> None
    [row, ..rest] -> Some(#(write(row), feed(rest, write)))
  }
}

fn apply_row_change(next: #(List(Value), RowFeed), change, row_number) {
  #(
    change(row_number, next.0),
    get_map_rows_from(next.1, row_number + 1, change),
  )
}

fn get_changed_feed_entry(feed: RowFeed, change, row_number) {
  feed.next()
  |> map(apply_row_change(_, change, row_number))
}
