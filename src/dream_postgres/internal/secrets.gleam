//// The secrets of a config: text to replace in SQL, and columns whose
//// values to replace. A program declares them with `config.secret_text` and
//// `config.secret_column`. They apply to each copy of a request that leaves
//// the process: the recording of a recorder, the SQL of a `PostgresError`,
//// and the text of the trace span of each statement.
////
//// This module is internal to Dream Postgres.

import dream_postgres/codec.{type Codec, codec_to_hidden}
import dream_postgres/error.{type Reason, SecretColumnNotReplaced}
import dream_postgres/internal/codec/codec_type.{encode}
import dream_postgres/internal/codec/value_reading.{type TypeLookup}
import dream_postgres/raw.{
  type Cell, type ColumnDescription, type StatementDescription,
  type TypeDescription, Binary, Null, Text,
}
import gleam/dict.{from_list, get}
import gleam/list.{append, filter, flatten, fold, index_map, try_map}
import gleam/result.{all, map_error, replace_error, try}
import gleam/string.{replace}

/// The secrets of a config.
pub opaque type Secrets {
  Secrets(texts: List(SecretText), columns: List(SecretColumn))
}

type SecretText {
  SecretText(secret: String, replacement: String)
}

type SecretColumn {
  SecretColumn(
    name: String,
    codec_name: String,
    accepts: fn(TypeDescription, TypeLookup) -> Bool,
    write: fn(TypeDescription, TypeLookup) -> Result(Cell, String),
  )
}

/// No secrets.
pub fn secrets() -> Secrets {
  Secrets(texts: [], columns: [])
}

/// Replaces each `secret` in the SQL of each copy with `replacement`. The
/// texts are replaced in the order they were added.
pub fn text(
  declared: Secrets,
  secret: String,
  with replacement: String,
) -> Secrets {
  Secrets(
    ..declared,
    texts: append(declared.texts, [SecretText(secret:, replacement:)]),
  )
}

/// Replaces the value of each column called `name` in the rows that a
/// recorder saves with `replacement`, written with `codec`. A NULL stays
/// NULL. The rows of a `run_sql` call are not read, so they do not change.
pub fn column(
  declared: Secrets,
  name: String,
  codec: Codec(a),
  with replacement: a,
) -> Secrets {
  let hidden_codec = codec_to_hidden(codec)
  let secret_column =
    SecretColumn(
      name:,
      codec_name: codec_type.name(hidden_codec),
      accepts: fn(description, lookup) {
        codec_type.accepts(hidden_codec, description, lookup)
      },
      write: fn(description, lookup) {
        encode(hidden_codec, replacement, description, lookup)
      },
    )
  Secrets(..declared, columns: append(declared.columns, [secret_column]))
}

/// The text with each secret text replaced.
@internal
pub fn apply_text_replacements(declared: Secrets, sql: String) -> String {
  fold(declared.texts, sql, fn(replaced, secret_text) {
    replace(replaced, each: secret_text.secret, with: secret_text.replacement)
  })
}

/// The rows of an answer with the value of each secret column replaced.
/// `types` holds the type of each column of the description.
@internal
pub fn apply_column_replacements(
  declared: Secrets,
  description: StatementDescription(String),
  types: List(TypeDescription),
  rows: List(List(Cell)),
) -> Result(List(List(Cell)), Reason) {
  let by_id =
    types
    |> list.map(get_type_entry)
    |> from_list
  use replacements <- result.map(
    description.columns
    |> index_map(fn(answer_column, position) {
      get_column_replacements(declared, answer_column, position, by_id)
    })
    |> all,
  )
  let by_position = from_list(flatten(replacements))
  list.map(rows, fn(row) {
    index_map(row, fn(row_cell, position) {
      apply_replacement(row_cell, position, by_position)
    })
  })
}

// The replacement cell of each secret column that has the name of the
// column of the answer at `position`.
fn get_column_replacements(
  declared: Secrets,
  answer_column: ColumnDescription(String),
  position: Int,
  by_id,
) -> Result(List(#(Int, Cell)), Reason) {
  declared.columns
  |> filter(has_column_name(_, answer_column))
  |> try_map(create_replacement(_, get(by_id, _), answer_column, position))
}

fn get_replacement_cell(
  secret_column: SecretColumn,
  type_description: TypeDescription,
  lookup: TypeLookup,
) -> Result(Cell, Reason) {
  case secret_column.accepts(type_description, lookup) {
    True ->
      secret_column.write(type_description, lookup)
      |> map_error(SecretColumnNotReplaced(
        column: secret_column.name,
        reason: _,
      ))
    False ->
      Error(SecretColumnNotReplaced(
        column: secret_column.name,
        reason: "the codec "
          <> secret_column.codec_name
          <> " does not take the type "
          <> type_description.name,
      ))
  }
}

// A NULL has no value to hide, so it stays NULL.
fn get_replaced_cell(row_cell: Cell, replacement: Result(Cell, Nil)) -> Cell {
  case row_cell, replacement {
    Binary(..), Ok(cell) | Text(..), Ok(cell) -> cell
    Null, Ok(_) -> Null
    Binary(..), Error(Nil) | Text(..), Error(Nil) | Null, Error(Nil) -> row_cell
  }
}

fn get_type_entry(type_description: TypeDescription) {
  #(type_description.id, type_description)
}

fn apply_replacement(row_cell, position, by_position) {
  get_replaced_cell(row_cell, get(by_position, position))
}

fn has_column_name(
  secret_column: SecretColumn,
  answer_column: ColumnDescription(String),
) -> Bool {
  secret_column.name == answer_column.name
}

fn get_replacement_entry(cell, position) {
  #(position, cell)
}

fn create_replacement(
  secret_column: SecretColumn,
  lookup,
  answer_column: ColumnDescription(String),
  position,
) {
  lookup(answer_column.type_id)
  |> replace_error(SecretColumnNotReplaced(
    column: secret_column.name,
    reason: "the answer has no type for the column",
  ))
  |> try(get_replacement_cell(secret_column, _, lookup))
  |> result.map(get_replacement_entry(_, position))
}
