//// How a session reads and writes its texts.
////
//// A server text is a name, a message or a SQL text that PostgreSQL
//// converts to and from the session's `client_encoding`. The text type of
//// a session says what the driver gives for such a text. A session of
//// `utf8_text` gives a `String`.
////
//// This module is internal to Dream Postgres.

import dream_postgres/internal/driver/replacement_text.{
  get_text_with_replacements,
}
import gleam/bit_array.{from_string, to_string}
import gleam/function.{identity}
import gleam/option.{type Option, Some, from_result}

/// The texts of a session: the `client_encoding` it starts with, how
/// bytes become a text and a text becomes bytes, how the text of an error
/// or a notice is read, and the SQL text that a span may record for a
/// statement.
pub opaque type SessionText(text) {
  SessionText(
    client_encoding: String,
    read: fn(BitArray) -> Result(text, Nil),
    write: fn(text) -> BitArray,
    read_report: fn(BitArray) -> text,
    span_sql: fn(text) -> Option(String),
  )
}

/// Texts are `String`. The session's `client_encoding` is `UTF8`. The
/// text of an error or a notice has U+FFFD in place of each part that is
/// not UTF-8, as psycopg reads its error fields.
pub fn utf8_text() -> SessionText(String) {
  SessionText(
    client_encoding: "UTF8",
    read: to_string,
    write: from_string,
    read_report: get_text_with_replacements,
    span_sql: Some,
  )
}

/// Texts are `BitArray`: the bytes the server sends, in its own encoding.
/// The session's `client_encoding` is `SQL_ASCII`, so PostgreSQL converts
/// nothing (psycopg reads bytes in the same way). A span records the SQL
/// of a statement only when it is UTF-8.
pub fn server_encoded_text() -> SessionText(BitArray) {
  SessionText(
    client_encoding: "SQL_ASCII",
    read: Ok,
    write: identity,
    read_report: identity,
    span_sql: get_utf8_sql,
  )
}

/// The `client_encoding` that the StartupMessage of the session sends.
pub fn get_client_encoding(session_text: SessionText(text)) -> String {
  session_text.client_encoding
}

/// Makes a text from the bytes that the server sent.
///
/// ## Returns
///
/// - `Ok(text)`: the text of the bytes
/// - `Error(Nil)`: the bytes are not a text of the session
pub fn read(
  session_text: SessionText(text),
  bytes: BitArray,
) -> Result(text, Nil) {
  session_text.read(bytes)
}

/// Makes a text from the bytes of a field of an error or a notice. The
/// read never fails: PostgreSQL can cut a character in a notice.
pub fn read_report(session_text: SessionText(text), bytes: BitArray) -> text {
  session_text.read_report(bytes)
}

/// Makes the bytes that the driver sends for a text.
pub fn write(session_text: SessionText(text), text: text) -> BitArray {
  session_text.write(text)
}

/// The text that a span records as `db.query.text` for the SQL of a
/// statement with no span text of its own.
///
/// ## Returns
///
/// - `Some(text)`: the SQL, as a span may record it
/// - `None`: the span records no text
pub fn get_span_sql(
  session_text: SessionText(text),
  sql: text,
) -> Option(String) {
  session_text.span_sql(sql)
}

fn get_utf8_sql(sql: BitArray) -> Option(String) {
  to_string(sql) |> from_result
}
