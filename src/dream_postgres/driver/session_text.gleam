//// How a session reads and writes its texts.
////
//// A server text is a name, a message or a SQL text that PostgreSQL
//// converts to and from the session's `client_encoding`. The text type of
//// a session says what the driver gives for such a text. A session of
//// `utf8_text` gives a `String`.
////
//// This module is internal to Dream Postgres.

import gleam/bit_array.{from_string, to_string}

/// The texts of a session: the `client_encoding` it starts with, and how
/// bytes become a text and a text becomes bytes.
pub opaque type SessionText(text) {
  SessionText(
    client_encoding: String,
    read: fn(BitArray) -> Result(text, Nil),
    write: fn(text) -> BitArray,
  )
}

/// Texts are `String`. The session's `client_encoding` is `UTF8`.
pub fn utf8_text() -> SessionText(String) {
  SessionText(client_encoding: "UTF8", read: to_string, write: from_string)
}

/// The `client_encoding` that the StartupMessage of the session sends.
pub fn client_encoding(session_text: SessionText(text)) -> String {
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

/// Makes the bytes that the driver sends for a text.
pub fn write(session_text: SessionText(text), text: text) -> BitArray {
  session_text.write(text)
}
