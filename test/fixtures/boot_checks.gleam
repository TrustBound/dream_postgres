//// The query checks of the boot check tests. Most are the queries of a
//// table `checked_users (id int4, email text, nickname text)`, listed
//// for `verify` in the shape of a generated model module: each query is
//// built with the placeholder of each parameter's codec.

import dream_postgres/boot_check.{type QueryCheck, command_check, query_check}
import dream_postgres/codec.{
  type Codec, type Field, array, field, get_codec_placeholder, int, multirange,
  nullable, text,
}
import dream_postgres/query.{named, parameter, query}
import dream_postgres/range.{type Range, EmptyRange}
import dream_postgres/row.{column, composite, row, single}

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
  |> parameter(int, get_codec_placeholder(int))
  |> query_check({
    use id <- column(int)
    use email <- column(text)
    use nickname <- column(nullable(text))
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
  |> parameter(int, get_codec_placeholder(int))
  |> parameter(text, get_codec_placeholder(text))
  |> parameter(nullable(text), get_codec_placeholder(nullable(text)))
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
  |> parameter(int, get_codec_placeholder(int))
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
  |> parameter(int, get_codec_placeholder(int))
  |> query_check(single(int))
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
  |> parameter(int, get_codec_placeholder(int))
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
  |> parameter(int, get_codec_placeholder(int))
  |> query_check(single(int))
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
  |> query_check(single(array(text)))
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
  |> query_check(single(codec.range(int)))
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
  |> query_check(single(multirange(int)))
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
  |> query_check(single(event_codec()))
}

fn event_codec() -> Codec(#(List(String), Range(Int), List(Range(Int)))) {
  composite(
    "checked_events",
    read: {
      use tags <- column(array(text))
      use during <- column(codec.range(int))
      use spans <- column(multirange(int))
      row(#(tags, during, spans))
    },
    write: event_fields,
    placeholder: #([], EmptyRange, []),
  )
}

fn event_fields(
  event: #(List(String), Range(Int), List(Range(Int))),
) -> List(Field) {
  [
    field(array(text), event.0),
    field(codec.range(int), event.1),
    field(multirange(int), event.2),
  ]
}
