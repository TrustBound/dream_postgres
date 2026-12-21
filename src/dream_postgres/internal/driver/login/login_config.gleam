//// The settings of a login, checked before any connection is made: the
//// user, the database, the password, the startup parameters, channel binding
//// and the protocol version. `driver/login` runs the login with them.
////
//// No value of this module holds the password as a string: `Password` holds
//// a function that gives it, and a function prints without its value. So
//// `string.inspect`, the status of a process and a crash report cannot
//// show it.
////
//// This module is internal to Dream Postgres.

import dream_postgres/internal/driver/encode.{serialize_length_field}
import dream_postgres/internal/driver/message.{type ProtocolVersion}
import dream_postgres/internal/driver/session_text.{
  type SessionText, get_client_encoding,
}
import gleam/bool.{guard}
import gleam/list.{append, filter, fold, try_each, try_fold}
import gleam/option.{type Option, None, Some}
import gleam/result.{replace, replace_error, try, unwrap}
import gleam/set.{type Set, insert}
import gleam/string.{byte_size, lowercase, to_graphemes}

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

/// A password, or none, kept in a function so that no value prints it.
pub opaque type Password {
  Password(read: fn() -> String)
  NoPassword
}

/// When the login binds SCRAM to the TLS connection. The settings are the
/// ones of libpq's `channel_binding` connection parameter.
pub type ChannelBindingSetting {
  /// Never use channel binding.
  DisableChannelBinding
  /// Use channel binding when the connection has TLS and the server offers
  /// SCRAM-SHA-256-PLUS. This is libpq's default.
  PreferChannelBinding
  /// Log in only with channel binding: the connection must have TLS, and
  /// the server must offer SCRAM-SHA-256-PLUS. Any other login request of
  /// the server is an error, and no password is sent for it.
  RequireChannelBinding
}

/// The checked settings of a login. Only `new` makes one.
pub opaque type LoginConfig(text) {
  LoginConfig(
    user: String,
    database: String,
    password: Password,
    parameters: List(#(String, String)),
    channel_binding: ChannelBindingSetting,
    protocol_version: ProtocolVersion,
    session_text: SessionText(text),
  )
}

/// Why `new` refuses the login settings.
pub type ConfigError {
  /// The user name is empty.
  EmptyUser
  /// The password holds a zero byte, which would end it early.
  ZeroByteInPassword
  /// A parameter name or value holds a zero byte. `user` and `database`
  /// are parameters too.
  ZeroByteInParameter(name: String)
  /// A parameter name is empty, which would end the parameter list early.
  EmptyParameterName
  /// A parameter name is given two times, or is `user` or `database`, which
  /// `new` takes as their own arguments. Names compare without case.
  DuplicateParameter(name: String)
  /// A `client_encoding` other than UTF-8. Every text of the driver is
  /// UTF-8.
  UnsupportedClientEncoding(value: String)
  /// The StartupMessage of the settings, with the parameters that `new`
  /// adds, is too long for its length field: `length` is above
  /// 2147483647. The length field counts itself.
  StartupMessageTooLong(length: Int)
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

/// Makes a password that a function gives each time the server asks for
/// it, for example from a secret store.
///
/// ## Parameters
///
/// - `read`: the function that gives the password
///
/// ## Returns
///
/// The password function.
pub fn get_password_function(read: fn() -> String) -> Password {
  Password(read:)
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

/// When the login binds SCRAM to the TLS connection.
pub fn get_channel_binding(config: LoginConfig(text)) -> ChannelBindingSetting {
  config.channel_binding
}

/// The protocol version that the login asks for.
pub fn protocol_version(config: LoginConfig(text)) -> ProtocolVersion {
  config.protocol_version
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
/// The StartupMessage gets `database`, then each parameter of the caller
/// (for example `options`), then `application_name` (the caller's, or
/// `default_application_name`), then the `client_encoding` of the session's
/// text (`UTF8` for `utf8_text`).
///
/// ## Parameters
///
/// - `user`: the database user
/// - `database`: the database, or the empty string for the user's name
/// - `password`: the password, read here once to check it
/// - `parameters`: the other startup parameters, in order. A
///   `client_encoding` must name UTF-8, as PostgreSQL spells it (for
///   example `UTF8`, `utf-8` or `unicode`).
/// - `channel_binding`: when to bind SCRAM to the TLS connection
/// - `protocol_version`: the protocol version to ask for
/// - `text`: how the session reads and writes its texts. The
///   StartupMessage gives the server its `client_encoding`.
///
/// ## Returns
///
/// - `Ok(LoginConfig(text))`: the checked settings, whose session reads
///   and writes texts of the type of `text`
/// - `Error(ConfigError)`: a value that the StartupMessage cannot hold, a
///   parameter given two times, an encoding other than UTF-8, or a
///   StartupMessage longer than its length field can hold
pub fn new(
  user user_name: String,
  database database_name: String,
  password given_password: Password,
  parameters caller_parameters: List(#(String, String)),
  channel_binding binding_setting: ChannelBindingSetting,
  protocol_version requested_version: ProtocolVersion,
  text session_text: SessionText(text),
) -> Result(LoginConfig(text), ConfigError) {
  use <- guard(user_name == "", Error(EmptyUser))
  use _ <- try(validate_password(given_password))
  let given = [
    #("user", user_name),
    #("database", database_name),
    ..caller_parameters
  ]
  use _ <- try(try_each(given, validate_parameter))
  use _ <- try(try_fold(given, set.new(), validate_unique_name))
  use _ <- try(try_each(caller_parameters, validate_client_encoding))
  let startup =
    get_startup_parameters(database_name, caller_parameters, session_text)
  use _ <- try(validate_startup_length(user_name, startup))
  Ok(LoginConfig(
    user: user_name,
    database: database_name,
    password: given_password,
    parameters: startup,
    channel_binding: binding_setting,
    protocol_version: requested_version,
    session_text:,
  ))
}

pub fn validate_password_text(text: String) -> Result(Nil, ConfigError) {
  use <- guard(string.contains(text, "\u{0000}"), Error(ZeroByteInPassword))
  Ok(Nil)
}

fn validate_password(given_password: Password) -> Result(Nil, ConfigError) {
  case given_password {
    Password(read:) -> validate_password_text(read())
    NoPassword -> Ok(Nil)
  }
}

fn validate_parameter(
  parameter: #(String, String),
) -> Result(Nil, ConfigError) {
  let #(name, value) = parameter
  use <- guard(name == "", Error(EmptyParameterName))
  let zero_byte =
    string.contains(name, "\u{0000}") || string.contains(value, "\u{0000}")
  use <- guard(zero_byte, Error(ZeroByteInParameter(name)))
  Ok(Nil)
}

fn validate_unique_name(
  seen: Set(String),
  parameter: #(String, String),
) -> Result(Set(String), ConfigError) {
  let name = lowercase(parameter.0)
  use <- guard(set.contains(seen, name), Error(DuplicateParameter(parameter.0)))
  Ok(insert(seen, name))
}

/// PostgreSQL's `clean_encoding_name` keeps the letters and digits of an
/// encoding name, in lower case. `utf8` and `unicode` both name UTF-8.
/// Only the value of `client_encoding` is read: the graphemes of a long
/// value of another parameter would take a long time to find.
fn validate_client_encoding(
  parameter: #(String, String),
) -> Result(Nil, ConfigError) {
  let #(name, value) = parameter
  use <- guard(lowercase(name) != "client_encoding", Ok(Nil))
  let clean_value = to_graphemes(lowercase(value)) |> filter(is_letter_or_digit)
  let utf8 = clean_value == ["u", "t", "f", "8"] || clean_value == unicode
  use <- guard(!utf8, Error(UnsupportedClientEncoding(value)))
  Ok(Nil)
}

/// The length is worked out from the lengths of the texts, so that no
/// bytes of the message are built for the check.
fn validate_startup_length(
  user_name: String,
  startup: List(#(String, String)),
) -> Result(Nil, ConfigError) {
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
  byte_size(parameter.0) + 1 + byte_size(parameter.1) + 1
}

const unicode = ["u", "n", "i", "c", "o", "d", "e"]

const letters_and_digits = "abcdefghijklmnopqrstuvwxyz0123456789"

fn is_letter_or_digit(grapheme: String) -> Bool {
  string.contains(letters_and_digits, grapheme)
}

fn get_startup_parameters(
  database_name: String,
  caller_parameters: List(#(String, String)),
  session_text: SessionText(text),
) -> List(#(String, String)) {
  let application_name =
    find_parameter(caller_parameters, "application_name")
    |> unwrap(#("application_name", default_application_name))
  [
    #("database", database_name),
    ..filter(caller_parameters, is_caller_parameter)
  ]
  |> append([
    application_name,
    #("client_encoding", get_client_encoding(session_text)),
  ])
}

fn is_caller_parameter(parameter: #(String, String)) -> Bool {
  let name = lowercase(parameter.0)
  name != "application_name" && name != "client_encoding"
}

fn find_parameter(
  caller_parameters: List(#(String, String)),
  name: String,
) -> Result(#(String, String), Nil) {
  case caller_parameters {
    [] -> Error(Nil)
    [parameter, ..rest] -> {
      use <- guard(lowercase(parameter.0) == name, Ok(parameter))
      find_parameter(rest, name)
    }
  }
}

fn get_password(text) {
  text
}
