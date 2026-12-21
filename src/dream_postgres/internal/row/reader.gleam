//// Row readers: the type, the functions that build one, the check of a
//// reader against the columns of a prepared statement, and the read of a
//// row. The module `dream_postgres/row` gives the public functions. A
//// composite codec reads the fields of a value with the same readers.
////
//// The check runs a reader with each codec's placeholder in place of the
//// values. So it lists the columns that the reader reads before any row
//// comes. The read of a row then follows that list, and refuses a reader
//// that reads other columns for some values.

import dream_postgres/error.{
  type Reason, AmbiguousColumnName, ColumnCountMismatch, ColumnReadTwice,
  ColumnTypeMismatch, CopyNeedsBinaryCodec, DecodeFailed, MixedColumnReaders,
  NoColumnAtPosition, NoColumnNamed, ProtocolViolation, ReaderDependsOnValue,
  UnexpectedNull, ValueOutOfRange,
}
import dream_postgres/internal/codec/codec_type.{
  type Codec, type Origin, type ReadIssue, NamedPart, NotSameType, decode,
  placeholder,
}
import dream_postgres/internal/codec/value_reading.{
  type DecodeIssue, type TypeLookup, Malformed, NullValue, OutOfRange,
}
import dream_postgres/internal/driver/message.{
  type Format, BinaryFormat, TextFormat,
}
import dream_postgres/raw.{
  type Cell, type ColumnDescription, type TypeDescription,
}
import gleam/dict.{from_list, get}
import gleam/dynamic.{type Dynamic}
import gleam/int.{to_string}
import gleam/list.{
  all, drop, filter, filter_map, find, first, index_map, length, reverse,
  try_map, zip,
}
import gleam/result.{map_error, replace_error, try, unwrap}
import gleam/set.{type Set, contains, insert, new}

/// Reads a row into a value of type `a`.
pub opaque type Row(a) {
  Finished(value: a)
  Reading(
    selector: Selector,
    codec_name: String,
    format: Format,
    accepts: fn(TypeDescription, TypeLookup) -> Bool,
    read: fn(Cell, TypeDescription, TypeLookup) -> Result(Row(a), DecodeIssue),
    read_part: fn(Dynamic, Origin) -> Result(Row(a), ReadIssue),
    skip: fn() -> Row(a),
  )
}

type Selector {
  Next
  At(position: Int)
  Named(name: String)
}

// --- The check -------------------------------------------------------------------

/// A column of a result, with the description of its type.
pub type DescribedColumn {
  DescribedColumn(
    column: ColumnDescription(String),
    type_description: TypeDescription,
  )
}

/// A reader checked against the columns of a result.
pub opaque type CheckedRow(a) {
  CheckedRow(
    reader: Row(a),
    /// What the reader reads, in order.
    reads: List(PlannedRead),
    /// The number of columns of the result.
    column_count: Int,
    /// The format of each column of the result, for the Bind message.
    formats: List(Format),
  )
}

// One read of the reader: which column, with which codec. The position
// counts from 0.
type PlannedRead {
  PlannedRead(
    selector: Selector,
    codec_name: String,
    format: Format,
    position: Int,
    column: DescribedColumn,
  )
}

type Step {
  Step(
    selector: Selector,
    codec_name: String,
    format: Format,
    accepts: fn(TypeDescription, TypeLookup) -> Bool,
  )
}

/// Reads the next column with the codec, then goes on with its value.
pub fn column(codec: Codec(a), next: fn(a) -> Row(b)) -> Row(b) {
  reading(Next, codec, next)
}

/// Reads the column at `position`, which counts from 1.
pub fn get_column_at(
  position: Int,
  codec: Codec(a),
  next: fn(a) -> Row(b),
) -> Row(b) {
  reading(At(position), codec, next)
}

/// Reads the column named `name`.
pub fn get_column_named(
  name: String,
  codec: Codec(a),
  next: fn(a) -> Row(b),
) -> Row(b) {
  reading(Named(name), codec, next)
}

/// Gives the value of the row.
pub fn row(value: a) -> Row(a) {
  Finished(value)
}

/// Reads a row of one column with the codec.
pub fn single(codec: Codec(a)) -> Row(a) {
  use value <- column(codec)
  row(value)
}

/// The formats in which the server must send the columns: the codec's
/// format for each column the reader reads, and text for the others.
pub fn get_result_formats(checked: CheckedRow(a)) -> List(Format) {
  checked.formats
}

/// Whether every codec the reader reads with uses the binary format, as
/// the fields of a composite value in binary need.
pub fn is_binary_only(checked: CheckedRow(a)) -> Bool {
  all(checked.reads, is_binary_read)
}

/// Checks that every codec the reader reads with uses the binary format,
/// as a binary COPY needs. The first codec in the text format gives
/// `CopyNeedsBinaryCodec` with its column.
pub fn require_binary_reads(checked: CheckedRow(a)) -> Result(Nil, Reason) {
  case find(checked.reads, is_text_read) {
    Error(Nil) -> Ok(Nil)
    Ok(read) ->
      Error(CopyNeedsBinaryCodec(
        position: read.position + 1,
        name: read.column.column.name,
        codec: read.codec_name,
      ))
  }
}

/// Checks the reader against the columns of a result, before the run:
/// each column it reads exists, is read one time, and has a type that
/// the codec takes.
pub fn check(
  reader: Row(a),
  columns: List(DescribedColumn),
  lookup: TypeLookup,
) -> Result(CheckedRow(a), Reason) {
  let steps = get_steps_of(reader, [])
  let column_count = length(columns)
  let numbered = index_map(columns, get_numbered_column)
  use found <- try(case all(steps, is_next_column) {
    True -> sort_by_position(steps, numbered, column_count)
    False -> get_by_selector(steps, numbered, column_count, [], new())
  })
  use reads <- try(try_map(found, fn(pair) { get_checked_read(pair, lookup) }))
  let read_formats =
    found
    |> list.map(get_read_format)
    |> from_list
  let formats = list.map(numbered, get_column_format(_, read_formats))
  Ok(CheckedRow(reader:, reads:, column_count:, formats:))
}

// --- The read of the parts of a composite value -------------------------------

/// Reads a value from the parts of a composite value, as `read_parameter`
/// reads a composite parameter: `column` reads the next part, and
/// `column_at` reads the part at its position. The reader must read every
/// part.
pub fn parse_parts(
  reader: Row(a),
  parts: List(#(Dynamic, Origin)),
) -> Result(a, ReadIssue) {
  parse_part_steps(reader, parts, length(parts), 0, 0)
}

// --- The read of a row --------------------------------------------------------------

/// Reads a row: its cells, one for each column of the result.
pub fn read(
  checked: CheckedRow(a),
  cells: List(Cell),
  lookup: TypeLookup,
) -> Result(a, Reason) {
  let cell_count = length(cells)
  case cell_count == checked.column_count {
    False ->
      Error(ProtocolViolation(
        "a row has "
        <> to_string(cell_count)
        <> " values, and the result has "
        <> to_string(checked.column_count)
        <> " columns",
      ))
    True -> {
      let by_position =
        cells
        |> index_map(get_numbered_value)
        |> from_list
      // Each planned position is less than the number of cells, so each
      // read finds its cell.
      let reads_with_cells =
        filter_map(checked.reads, get_planned_value(_, by_position))
      parse_steps(checked.reader, reads_with_cells, lookup, 1)
    }
  }
}

fn reading(
  selector: Selector,
  codec: Codec(a),
  next: fn(a) -> Row(b),
) -> Row(b) {
  Reading(
    selector:,
    codec_name: codec_type.name(codec),
    format: codec_type.format(codec),
    accepts: fn(description, lookup) {
      codec_type.accepts(codec, description, lookup)
    },
    read: fn(value, description, lookup) {
      deserialize_step(value, description, lookup, codec, next)
    },
    read_part: fn(content, origin) { read_step(content, origin, codec, next) },
    skip: fn() { get_next_placeholder(next, codec) },
  )
}

fn get_steps_of(reader: Row(a), steps: List(Step)) -> List(Step) {
  case reader {
    Finished(..) -> reverse(steps)
    Reading(selector:, codec_name:, format:, accepts:, skip:, ..) ->
      get_steps_of(skip(), [
        Step(selector:, codec_name:, format:, accepts:),
        ..steps
      ])
  }
}

fn sort_by_position(
  steps: List(Step),
  numbered: List(#(Int, DescribedColumn)),
  column_count: Int,
) -> Result(List(#(Step, #(Int, DescribedColumn))), Reason) {
  let expected = length(steps)
  case expected == column_count {
    True -> Ok(zip(steps, numbered))
    False -> Error(ColumnCountMismatch(expected:, got: column_count))
  }
}

fn get_by_selector(
  steps: List(Step),
  numbered: List(#(Int, DescribedColumn)),
  column_count: Int,
  found: List(#(Step, #(Int, DescribedColumn))),
  seen: Set(Int),
) -> Result(List(#(Step, #(Int, DescribedColumn))), Reason) {
  case steps {
    [] -> Ok(reverse(found))
    [step, ..rest] -> {
      use match <- try(get_column_of(step.selector, numbered, column_count))
      let #(index, described) = match
      use Nil <- try(get_unseen_column(seen, index, described))
      get_by_selector(
        rest,
        numbered,
        column_count,
        [#(step, match), ..found],
        insert(seen, index),
      )
    }
  }
}

fn get_unseen_column(
  seen: Set(Int),
  index: Int,
  described: DescribedColumn,
) -> Result(Nil, Reason) {
  case contains(seen, index) {
    True ->
      Error(ColumnReadTwice(position: index + 1, name: described.column.name))
    False -> Ok(Nil)
  }
}

fn get_column_of(
  selector: Selector,
  numbered: List(#(Int, DescribedColumn)),
  column_count: Int,
) -> Result(#(Int, DescribedColumn), Reason) {
  case selector {
    Next -> Error(MixedColumnReaders)
    At(position:) -> get_column_at_position(numbered, position, column_count)
    Named(name:) -> format_column_of_name(numbered, name)
  }
}

fn get_column_at_position(
  numbered: List(#(Int, DescribedColumn)),
  position: Int,
  column_count: Int,
) -> Result(#(Int, DescribedColumn), Reason) {
  case filter(numbered, has_position(_, position)) {
    [match, ..] -> Ok(match)
    [] -> Error(NoColumnAtPosition(position:, columns: column_count))
  }
}

fn format_column_of_name(
  numbered: List(#(Int, DescribedColumn)),
  name: String,
) -> Result(#(Int, DescribedColumn), Reason) {
  case filter(numbered, has_name(_, name)) {
    [] -> Error(NoColumnNamed(name:))
    [match] -> Ok(match)
    matches -> Error(AmbiguousColumnName(name:, count: length(matches)))
  }
}

fn get_checked_read(
  pair: #(Step, #(Int, DescribedColumn)),
  lookup: TypeLookup,
) -> Result(PlannedRead, Reason) {
  let #(step, #(index, described)) = pair
  case step.accepts(described.type_description, lookup) {
    True ->
      Ok(PlannedRead(
        selector: step.selector,
        codec_name: step.codec_name,
        format: step.format,
        position: index,
        column: described,
      ))
    False ->
      Error(ColumnTypeMismatch(
        position: index + 1,
        name: described.column.name,
        database_type: described.type_description.name,
        codec: step.codec_name,
      ))
  }
}

fn parse_part_steps(
  reader: Row(a),
  parts: List(#(Dynamic, Origin)),
  part_count: Int,
  next_index: Int,
  read_count: Int,
) -> Result(a, ReadIssue) {
  case reader {
    Finished(value:) if read_count == part_count -> Ok(value)
    Finished(..) -> Error(NotSameType)
    Reading(selector:, read_part:, ..) ->
      parse_part(selector, next_index, parts, read_part, part_count, read_count)
  }
}

fn get_part_index(
  selector: Selector,
  next_index: Int,
) -> Result(Int, ReadIssue) {
  case selector {
    Next -> Ok(next_index)
    At(position:) -> Ok(position - 1)
    Named(name:) -> Error(NamedPart(name:))
  }
}

fn get_part_at(
  parts: List(#(Dynamic, Origin)),
  index: Int,
) -> Result(#(Dynamic, Origin), ReadIssue) {
  case index < 0 {
    True -> Error(NotSameType)
    False ->
      parts
      |> drop(index)
      |> first
      |> replace_error(NotSameType)
  }
}

fn parse_steps(
  reader: Row(a),
  reads: List(#(PlannedRead, Cell)),
  lookup: TypeLookup,
  count: Int,
) -> Result(a, Reason) {
  case reader, reads {
    Finished(value:), [] -> Ok(value)
    Reading(selector:, codec_name:, read:, ..), [#(planned, value), ..rest]
      if selector == planned.selector && codec_name == planned.codec_name
    -> parse_column(read, value, planned, lookup, rest, count)
    _, _ -> Error(ReaderDependsOnValue(read: count))
  }
}

fn deserialize_reason(issue: DecodeIssue, planned: PlannedRead) -> Reason {
  let position = planned.position + 1
  let name = planned.column.column.name
  create_decode_reason(issue, position, name)
}

fn is_binary_read(read: PlannedRead) -> Bool {
  read.format == BinaryFormat
}

fn is_text_read(read: PlannedRead) -> Bool {
  read.format == TextFormat
}

fn get_numbered_column(column, index) {
  #(index, column)
}

fn is_next_column(step: Step) -> Bool {
  step.selector == Next
}

fn get_read_format(pair: #(Step, #(Int, DescribedColumn))) {
  #(pair.1.0, { pair.0 }.format)
}

fn get_column_format(numbered_column: #(Int, DescribedColumn), read_formats) {
  get(read_formats, numbered_column.0)
  |> unwrap(TextFormat)
}

fn get_numbered_value(value, index) {
  #(index, value)
}

fn get_value_pair(value, planned) {
  #(planned, value)
}

fn get_planned_value(planned: PlannedRead, by_position) {
  get(by_position, planned.position)
  |> result.map(get_value_pair(_, planned))
}

fn deserialize_step(value, description, lookup, codec, next) {
  decode(codec, value, description, lookup)
  |> result.map(next)
}

fn read_step(content, origin, codec, next) {
  codec_type.read(codec, content, origin)
  |> result.map(next)
}

fn get_next_placeholder(next, codec) {
  next(placeholder(codec))
}

fn has_position(pair: #(Int, DescribedColumn), position) -> Bool {
  pair.0 == position - 1
}

fn has_name(pair: #(Int, DescribedColumn), name) -> Bool {
  { pair.1 }.column.name == name
}

fn parse_part(
  selector: Selector,
  next_index: Int,
  parts: List(#(Dynamic, Origin)),
  read_part: fn(Dynamic, Origin) -> Result(Row(a), ReadIssue),
  part_count: Int,
  read_count: Int,
) {
  use index <- try(get_part_index(selector, next_index))
  use #(content, origin) <- try(get_part_at(parts, index))
  use next <- try(read_part(content, origin))
  parse_part_steps(next, parts, part_count, index + 1, read_count + 1)
}

fn parse_column(
  read,
  value: Cell,
  planned: PlannedRead,
  lookup: fn(Int) -> Result(TypeDescription, Nil),
  rest: List(#(PlannedRead, Cell)),
  count: Int,
) {
  use next <- try(
    read(value, planned.column.type_description, lookup)
    |> map_error(fn(issue) { deserialize_reason(issue, planned) }),
  )
  parse_steps(next, rest, lookup, count + 1)
}

fn create_decode_reason(issue: DecodeIssue, position, name) {
  case issue {
    NullValue -> UnexpectedNull(position:, name:)
    OutOfRange(value:) -> ValueOutOfRange(position:, name:, value:)
    Malformed(reason:) -> DecodeFailed(position:, name:, reason:)
  }
}
