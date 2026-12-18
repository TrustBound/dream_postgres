//// The query checks of the boot check tests. Most are the queries of a
//// table `checked_users (id int4, email text, nickname text)`, listed
//// for `verify` in the shape of a generated model module: each query is
//// built with the placeholder of each parameter's codec.

import dream_postgres/boot_check.{type QueryCheck, command_check, query_check}
import dream_postgres/codec
import dream_postgres/query.{named, parameter, query}
import dream_postgres/range.{type Range, EmptyRange}
import dream_postgres/row.{column, row}

/// The columns of the table, as SQL for `CREATE TEMPORARY TABLE`.
pub const columns = "(id int4, email text, nickname text)"

/// The columns of the table with `nickname` changed to `int4`.
pub const changed_columns = "(id int4, email text, nickname int4)"

/// The columns of the table with no `nickname`.
pub const missing_columns = "(id int4, email text)"

/// The columns of the table `checked_events`: an array, a range and a
/// multirange.
pub const container_columns =
  "(tags text[], during int4range, spans int4multirange)"

/// Every query of the table: `user.read`, `user.create` and
/// `user.delete`.
///
/// ## Example
///
/// ```gleam
/// verify(connection, [boot_checks.queries()])
/// ```
pub fn queries() -> List(QueryCheck) {
  [read(), create(), delete()]
}

/// `user.read`: reads the three columns of the user with an id.
///
/// ## Example
///
/// ```gleam
/// verify(connection, [[boot_checks.read()]])
/// ```
pub fn read() -> QueryCheck {
  query("SELECT id, email, nickname FROM checked_users WHERE id = $1")
  |> named("user.read")
  |> parameter(codec.int, codec.get_codec_placeholder(codec.int))
  |> query_check({
    use id <- column(codec.int)
    use email <- column(codec.text)
    use nickname <- column(codec.nullable(codec.text))
    row(#(id, email, nickname))
  })
}

/// `user.create`: inserts a user.
///
/// ## Example
///
/// ```gleam
/// verify(connection, [[boot_checks.create()]])
/// ```
pub fn create() -> QueryCheck {
  query("INSERT INTO checked_users (id, email, nickname) VALUES ($1, $2, $3)")
  |> named("user.create")
  |> parameter(codec.int, codec.get_codec_placeholder(codec.int))
  |> parameter(codec.text, codec.get_codec_placeholder(codec.text))
  |> parameter(
    codec.nullable(codec.text),
    codec.get_codec_placeholder(codec.nullable(codec.text)),
  )
  |> command_check
}

/// `user.delete`: deletes the user with an id.
///
/// ## Example
///
/// ```gleam
/// verify(connection, [[boot_checks.delete()]])
/// ```
pub fn delete() -> QueryCheck {
  query("DELETE FROM checked_users WHERE id = $1")
  |> named("user.delete")
  |> parameter(codec.int, codec.get_codec_placeholder(codec.int))
  |> command_check
}

/// `user.find_by_email`, which gives its `text` parameter with the `int`
/// codec.
///
/// ## Example
///
/// ```gleam
/// verify(connection, [[boot_checks.find_with_wrong_codec()]])
/// ```
pub fn find_with_wrong_codec() -> QueryCheck {
  query("SELECT id FROM checked_users WHERE email = $1")
  |> named("user.find_by_email")
  |> parameter(codec.int, codec.get_codec_placeholder(codec.int))
  |> query_check(row.single(codec.int))
}

/// `user.insert_one`: inserts the row with the id 1 into the table
/// `checked_rows (id int4)` of `run_with_table`.
///
/// ## Example
///
/// ```gleam
/// verify(connection, [[boot_checks.insert_one()]])
/// ```
pub fn insert_one() -> QueryCheck {
  query("INSERT INTO checked_rows (id) VALUES ($1)")
  |> named("user.insert_one")
  |> parameter(codec.int, codec.get_codec_placeholder(codec.int))
  |> command_check
}

/// `server.add_one`: reads a number from a parameter, on no table.
///
/// ## Example
///
/// ```gleam
/// verify(pool, [[boot_checks.add_one()]])
/// ```
pub fn add_one() -> QueryCheck {
  query("SELECT $1::int4 + 1")
  |> named("server.add_one")
  |> parameter(codec.int, codec.get_codec_placeholder(codec.int))
  |> query_check(row.single(codec.int))
}

/// `event.tags`: reads an array column of the table `checked_events`.
///
/// ## Example
///
/// ```gleam
/// verify(connection, [[boot_checks.read_array()]])
/// ```
pub fn read_array() -> QueryCheck {
  query("SELECT tags FROM checked_events")
  |> named("event.tags")
  |> query_check(row.single(codec.array(codec.text)))
}

/// `event.during`: reads a range column of the table `checked_events`.
///
/// ## Example
///
/// ```gleam
/// verify(connection, [[boot_checks.read_range()]])
/// ```
pub fn read_range() -> QueryCheck {
  query("SELECT during FROM checked_events")
  |> named("event.during")
  |> query_check(row.single(codec.range(codec.int)))
}

/// `event.spans`: reads a multirange column of the table `checked_events`.
///
/// ## Example
///
/// ```gleam
/// verify(connection, [[boot_checks.read_multirange()]])
/// ```
pub fn read_multirange() -> QueryCheck {
  query("SELECT spans FROM checked_events")
  |> named("event.spans")
  |> query_check(row.single(codec.multirange(codec.int)))
}

/// `event.row`: reads each row of the table `checked_events` as a value of
/// its composite type.
///
/// ## Example
///
/// ```gleam
/// verify(connection, [[boot_checks.read_composite()]])
/// ```
pub fn read_composite() -> QueryCheck {
  query("SELECT checked_events FROM checked_events")
  |> named("event.row")
  |> query_check(row.single(event_codec()))
}

fn event_codec() -> codec.Codec(#(List(String), Range(Int), List(Range(Int)))) {
  row.composite(
    "checked_events",
    read: {
      use tags <- column(codec.array(codec.text))
      use during <- column(codec.range(codec.int))
      use spans <- column(codec.multirange(codec.int))
      row(#(tags, during, spans))
    },
    write: event_fields,
    placeholder: #([], EmptyRange, []),
  )
}

fn event_fields(
  event: #(List(String), Range(Int), List(Range(Int))),
) -> List(codec.Field) {
  [
    codec.field(codec.array(codec.text), event.0),
    codec.field(codec.range(codec.int), event.1),
    codec.field(codec.multirange(codec.int), event.2),
  ]
}
