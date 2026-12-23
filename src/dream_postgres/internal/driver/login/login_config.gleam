//// The settings of a login, checked before any connection is made: the
//// user, database, password and startup parameters. `driver/login` runs the login with them.
////
//// No value of this module holds the password as a string: `Password` holds
//// a function that gives it, and a function prints without its value. So
//// `string.inspect`, the status of a process and a crash report cannot
//// show it.
////
//// This module is internal to Dream Postgres.

import dream_postgres/error.{
  type ConfigFault, EmptyUser, StartupMessageTooLong, ZeroByteInParameter,
  ZeroByteInPassword,
}
import dream_postgres/internal/driver/encode.{serialize_length_field}
import dream_postgres/internal/driver/session_text.{
  type SessionText, get_client_encoding,
}
import gleam/bit_array.{byte_size, from_string}
import gleam/bool.{guard}
import gleam/list.{fold, try_each}
import gleam/option.{type Option, None, Some}
import gleam/result.{replace, replace_error, try}
import gleam/string.{contains}

/// The `application_name` that the login sends when the caller gives none.
pub const default_application_name = "dream_postgres"

/// The longest password, in bytes, that a cleartext login sends: 65530.
///
/// PostgreSQL reads a PasswordMessage with `pq_getmessage(&buf,
/// PG_MAX_AUTH_TOKEN_LENGTH)` (`src/backend/libpq/auth.c:739`), and
/// `PG_MAX_AUTH_TOKEN_LENGTH` is 65535 (`src/include/libpq/auth.h:33`).
/// `pq_getmessage` (`src/backend/libpq/pqcomm.c:1220`) refuses a length
/// field above that limit. The length field counts itself (4 bytes), the
/// password and its zero byte: 4 + 65530 + 1 = 65535. A longer password
/// is a message that the server refuses, so the login does not send it.
///
/// Only the cleartext login sends the password. MD5 sends a hash of 35
/// characters, and SCRAM only makes its keys from the password (after
/// SASLprep). So the limit applies to the cleartext login alone.
pub const longest_password = 65_530

/// The config captures an immutable value. The closure only keeps the
/// password out of printed settings. Validation sees exactly the value
/// that the login will read.
pub opaque type Password {
  Password(read: fn() -> String)
  NoPassword
}

/// The checked settings of a login. Only `new` makes one.
pub opaque type LoginConfig(text) {
  LoginConfig(
    user: String,
    database: String,
    password: Password,
    parameters: List(#(String, String)),
    session_text: SessionText(text),
  )
}

/// Makes a password.
///
/// ## Parameters
///
/// - `text`: the password
///
/// ## Returns
///
/// The password, in a function.
pub fn password(text: String) -> Password {
  Password(read: fn() { get_password(text) })
}

/// Gives no password: the login fails if the server asks for one.
///
/// ## Returns
///
/// No password.
pub fn no_password() -> Password {
  NoPassword
}

/// The database that the server opens for the login.
///
/// ## Parameters
///
/// - `config`: the login settings
///
/// ## Returns
///
/// The database of the settings, or the user's name for an empty one: the
/// server opens the database with the user's name then (PostgreSQL docs,
/// protocol-message-formats, StartupMessage `database`).
pub fn database(config: LoginConfig(text)) -> String {
  case config.database {
    "" -> config.user
    database_name -> database_name
  }
}

/// The user that logs in.
pub fn user(config: LoginConfig(text)) -> String {
  config.user
}

/// The password of the settings.
pub fn create_login_password(config: LoginConfig(text)) -> Password {
  config.password
}

/// The startup parameters in the order of the StartupMessage: `database`,
/// each parameter of the caller, `application_name`, then
/// `client_encoding`. `user` is not one of them.
pub fn parameters(config: LoginConfig(text)) -> List(#(String, String)) {
  config.parameters
}

/// How the session of the login reads and writes its texts.
pub fn session_text(config: LoginConfig(text)) -> SessionText(text) {
  config.session_text
}

/// Reads the password now, from its function.
///
/// ## Returns
///
/// - `Some(text)`: the text that the password's function gives
/// - `None`: the settings have no password
pub fn format_password_text(given_password: Password) -> Option(String) {
  case given_password {
    Password(read:) -> Some(read())
    NoPassword -> None
  }
}

/// Checks the settings of a login. No connection is needed.
///
/// The wire keys are fixed and unique. Only the server-text client
/// supplies an options string. The session decides the encoding.
///
/// ## Parameters
///
/// - user and database name the target account and database.
/// - password is read once to validate its bytes.
/// - options contains server settings for a server-text session.
/// - text selects UTF8 or SQL_ASCII.
///
/// ## Returns
///
/// Validated login settings or the precise public configuration fault.
pub fn new(
  user user_name: String,
  database database_name: String,
  password given_password: Password,
  options options: Option(String),
  text session_text: SessionText(text),
) -> Result(LoginConfig(text), ConfigFault) {
  use <- guard(user_name == "", Error(EmptyUser))
  use _ <- try(validate_password(given_password))
  let defaults = [
    #("application_name", default_application_name),
    #("client_encoding", get_client_encoding(session_text)),
  ]
  let extra = case options {
    None -> defaults
    Some(value) -> [#("options", value), ..defaults]
  }
  let startup = [#("database", database_name), ..extra]
  use _ <- try(try_each([#("user", user_name), ..startup], validate_parameter))
  use _ <- try(validate_startup_length(user_name, startup))
  Ok(LoginConfig(
    user: user_name,
    database: database_name,
    password: given_password,
    parameters: startup,
    session_text:,
  ))
}

fn validate_password_text(text: String) -> Result(Nil, ConfigFault) {
  use <- guard(contains(text, "\u{0000}"), Error(ZeroByteInPassword))
  Ok(Nil)
}

fn validate_password(given_password: Password) -> Result(Nil, ConfigFault) {
  case given_password {
    Password(read:) -> validate_password_text(read())
    NoPassword -> Ok(Nil)
  }
}

fn validate_parameter(
  parameter: #(String, String),
) -> Result(Nil, ConfigFault) {
  let #(name, value) = parameter
  let zero_byte = contains(value, "\u{0000}")
  use <- guard(zero_byte, Error(ZeroByteInParameter(name)))
  Ok(Nil)
}

fn validate_startup_length(
  user_name: String,
  startup: List(#(String, String)),
) -> Result(Nil, ConfigFault) {
  let length = get_startup_message_length(user_name, startup)
  serialize_length_field(length)
  |> replace_error(StartupMessageTooLong(length))
  |> replace(Nil)
}

/// The length field of the StartupMessage of `user_name` and `startup`,
/// worked out from the lengths of the texts alone, with no bytes built:
/// the length field itself, the protocol version, each name and value with
/// its zero byte, and the zero byte that ends the list.
fn get_startup_message_length(
  user_name: String,
  startup: List(#(String, String)),
) -> Int {
  let length_and_version = 8
  let end_of_list = 1
  fold(
    startup,
    length_and_version
      + end_of_list
      + get_parameter_length(#("user", user_name)),
    add_parameter_length,
  )
}

fn add_parameter_length(total: Int, parameter: #(String, String)) -> Int {
  total + get_parameter_length(parameter)
}

/// A name and a value, each with its zero byte.
fn get_parameter_length(parameter: #(String, String)) -> Int {
  byte_size(from_string(parameter.0))
  + 1
  + byte_size(from_string(parameter.1))
  + 1
}

fn get_password(text) {
  text
}
