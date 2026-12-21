//// Reads the bytes that PostgreSQL sends as messages.
////
//// Each function here is pure: it reads the bytes it gets and touches no
//// socket. Each layout is the one of the PostgreSQL documentation, chapter
//// "Frontend/Backend Protocol", section "Message Formats".
////
//// The bytes can end anywhere. When they end inside a message, the answer
//// is `NeedMoreBytes`, never an error: read more bytes and call the
//// function again with all of them. A whole message that does not have the
//// layout of its type is a `ProtocolError`.
////
//// NegotiateProtocolVersion: the docs call its first field the newest
//// minor version, but PostgreSQL 16.16, 17.12, 18.7 and 19.0 all send the
//// whole version number (196608 for 3.0, 196610 for 3.2), as the
//// recordings in `test/driver/recorded` show. The decoder reads the field
//// as a 16-bit major and a 16-bit minor version. Do not change it to match
//// the docs.
////
//// This module is internal to Dream Postgres.

import dream_postgres/internal/driver/message.{
  type BackendMessage, type DecodeStep, type EncryptionAnswer, type Format,
  type ProtocolError, type ResultColumn, type ServerReport,
  type TransactionStatus, AuthenticationCleartextPassword, AuthenticationGss,
  AuthenticationGssContinue, AuthenticationKerberosV5, AuthenticationMd5Password,
  AuthenticationOk, AuthenticationSasl, AuthenticationSaslContinue,
  AuthenticationSaslFinal, AuthenticationSspi, BackendKeyData, BinaryFormat,
  BindComplete, ClientEncodingChanged, CloseComplete, CommandComplete,
  CopyBothResponse, CopyDataFromServer, CopyDoneFromServer, CopyInResponse,
  CopyOutResponse, DataRow, Decoded, EmptyQueryResponse, EncryptionAccepted,
  EncryptionErrorResponse, EncryptionRefused, ErrorResponse,
  FunctionCallResponse, Idle, InFailedTransaction, InTransaction,
  InvalidMessageBody, InvalidMessageLength, InvalidReportNumber,
  InvalidSecretKeyLength, InvalidUtf8, MissingReportField, NeedMoreBytes,
  NegotiateProtocolVersion, NoData, NoticeResponse, NotificationResponse,
  ParameterDescriptions, ParameterStatus, ParseComplete, PortalSuspended,
  ReadyForQuery, ResultColumn, RowDescription, ServerReport, TextFormat,
  UnknownAnswer, UnknownAuthenticationRequest, UnknownFormatCode,
  UnknownMessageType, UnknownTransactionStatus,
}
import dream_postgres/internal/driver/replacement_text.{
  get_text_with_replacements,
}
import dream_postgres/internal/driver/session_text.{
  type SessionText, get_client_encoding, read, read_report,
}
import dream_postgres/raw.{type ParameterDescription, ColumnDescription}
import gleam/bit_array.{byte_size, from_string, to_string}
import gleam/bool.{guard}
import gleam/int.{parse}
import gleam/list.{contains, fold, key_find, reverse, try_map}
import gleam/option.{type Option, None, Some, from_result}
import gleam/pair
import gleam/result.{map, replace_error, try}
import gleam/set.{type Set, insert}

/// The request codes of the Authentication messages that the protocol
/// defines.
const authentication_codes = [0, 2, 3, 5, 7, 8, 9, 10, 11, 12]

// The type bytes of the messages whose decoders name them in errors.
const authentication_byte = 82

const backend_key_data_byte = 75

const negotiate_protocol_version_byte = 118

const ready_for_query_byte = 90

const parameter_description_byte = 116

const row_description_byte = 84

const data_row_byte = 68

const function_call_response_byte = 86

const parameter_status_byte = 83

const notification_response_byte = 65

// The field codes of an ErrorResponse or a NoticeResponse (PostgreSQL
// documentation, "Error and Notice Message Fields").
const localized_severity_code = 83

const severity_code = 86

const sqlstate_code = 67

const message_code = 77

const detail_code = 68

const hint_code = 72

const position_code = 80

const internal_position_code = 112

const internal_query_code = 113

const context_code = 87

const schema_code = 115

const table_code = 116

const column_code = 99

const data_type_code = 100

const constraint_code = 110

const file_code = 70

const line_code = 76

const routine_code = 82

/// The report fields that `ServerReport` has a field of its own for.
const named_report_fields = [
  localized_severity_code, severity_code, sqlstate_code, message_code,
  detail_code, hint_code, position_code, internal_position_code,
  internal_query_code, context_code, schema_code, table_code, column_code,
  data_type_code, constraint_code, file_code, line_code, routine_code,
]

/// Reads the first message of the bytes from the server.
///
/// ## Parameters
///
/// - `bytes`: the bytes read so far, from the start of a message
/// - `session_text`: how the session reads the texts of the server
///
/// ## Returns
///
/// - `Ok(Decoded(message, rest))`: the first message, and the bytes after
///   it
/// - `Ok(NeedMoreBytes)`: the bytes end inside the first message
/// - `Error(ProtocolError)`: the first message is not valid
pub fn deserialize_backend(
  bytes: BitArray,
  session_text: SessionText(text),
) -> Result(DecodeStep(BackendMessage(text)), ProtocolError) {
  case bytes {
    <<type_byte, length:32-signed, after_length:bytes>> ->
      split_message(type_byte, length, after_length, session_text)
    _ -> Ok(NeedMoreBytes)
  }
}

/// Reads the answer to an SslRequest: `S`, `N`, `E` or another byte.
///
/// ## Parameters
///
/// - `bytes`: the bytes read so far after the SslRequest
///
/// ## Returns
///
/// - `Decoded(answer, rest)`: the answer, and the bytes after it
/// - `NeedMoreBytes`: no byte yet
pub fn deserialize_ssl_answer(bytes: BitArray) -> DecodeStep(EncryptionAnswer) {
  parse_encryption_answer(bytes, "S")
}

/// Reads the answer to a GssEncryptionRequest: `G`, `N`, `E` or another
/// byte.
///
/// ## Parameters
///
/// - `bytes`: the bytes read so far after the GssEncryptionRequest
///
/// ## Returns
///
/// - `Decoded(answer, rest)`: the answer, and the bytes after it
/// - `NeedMoreBytes`: no byte yet
pub fn deserialize_gss_encryption_answer(
  bytes: BitArray,
) -> DecodeStep(EncryptionAnswer) {
  parse_encryption_answer(bytes, "G")
}

fn parse_encryption_answer(
  bytes: BitArray,
  accept_byte: String,
) -> DecodeStep(EncryptionAnswer) {
  case bytes {
    <<"N", rest:bytes>> -> Decoded(EncryptionRefused, rest)
    <<"E", rest:bytes>> -> Decoded(EncryptionErrorResponse, rest)
    <<answer, rest:bytes>> ->
      Decoded(accepted_answer(answer, accept_byte), rest)
    _ -> NeedMoreBytes
  }
}

fn accepted_answer(answer: Int, accept_byte: String) -> EncryptionAnswer {
  case <<answer>> == <<accept_byte:utf8>> {
    True -> EncryptionAccepted
    False -> UnknownAnswer(answer)
  }
}

fn split_message(
  type_byte: Int,
  length: Int,
  after_length: BitArray,
  session_text: SessionText(text),
) -> Result(DecodeStep(BackendMessage(text)), ProtocolError) {
  use <- guard(length < 4, Error(InvalidMessageLength(type_byte, length)))
  case after_length {
    <<body:bytes-size(length - 4), rest:bytes>> ->
      deserialize_body(type_byte, body, session_text) |> map(Decoded(_, rest))
    _ -> Ok(NeedMoreBytes)
  }
}

fn deserialize_body(
  type_byte: Int,
  body: BitArray,
  session_text: SessionText(text),
) -> Result(BackendMessage(text), ProtocolError) {
  case <<type_byte>> {
    <<"R">> -> authentication(body)
    <<"K">> -> parse_backend_key_data(body)
    <<"2">> -> parse_no_body(body, type_byte, BindComplete)
    <<"3">> -> parse_no_body(body, type_byte, CloseComplete)
    <<"C">> -> parse_one_string(body, type_byte) |> map(CommandComplete)
    <<"d">> -> Ok(CopyDataFromServer(body))
    <<"c">> -> parse_no_body(body, type_byte, CopyDoneFromServer)
    <<"G">> -> copy_response(body, type_byte, CopyInResponse)
    <<"H">> -> copy_response(body, type_byte, CopyOutResponse)
    <<"W">> -> copy_response(body, type_byte, CopyBothResponse)
    <<"D">> -> parse_data_row(body)
    <<"I">> -> parse_no_body(body, type_byte, EmptyQueryResponse)
    <<"E">> ->
      parse_server_report(body, type_byte, session_text) |> map(ErrorResponse)
    <<"V">> -> parse_function_call_response(body)
    <<"v">> -> parse_negotiate_protocol_version(body)
    <<"n">> -> parse_no_body(body, type_byte, NoData)
    <<"N">> ->
      parse_server_report(body, type_byte, session_text) |> map(NoticeResponse)
    <<"A">> -> parse_notification_response(body, session_text)
    <<"t">> -> parse_parameter_descriptions(body)
    <<"S">> -> parse_parameter_status(body, session_text)
    <<"1">> -> parse_no_body(body, type_byte, ParseComplete)
    <<"s">> -> parse_no_body(body, type_byte, PortalSuspended)
    <<"Z">> -> handle_ready_for_query(body)
    <<"T">> -> parse_row_description(body, session_text)
    _ -> Error(UnknownMessageType(type_byte))
  }
}

// Authentication ------------------------------------------------------------

fn authentication(
  body: BitArray,
) -> Result(BackendMessage(text), ProtocolError) {
  case body {
    <<0:32>> -> Ok(AuthenticationOk)
    <<2:32>> -> Ok(AuthenticationKerberosV5)
    <<3:32>> -> Ok(AuthenticationCleartextPassword)
    <<5:32, salt:bytes-size(4)>> -> Ok(AuthenticationMd5Password(salt))
    <<7:32>> -> Ok(AuthenticationGss)
    <<8:32, data:bytes>> -> Ok(AuthenticationGssContinue(data))
    <<9:32>> -> Ok(AuthenticationSspi)
    <<10:32, names:bytes>> ->
      parse_string_list(names, authentication_byte, [])
      |> map(AuthenticationSasl)
    <<11:32, data:bytes>> -> Ok(AuthenticationSaslContinue(data))
    <<12:32, data:bytes>> -> Ok(AuthenticationSaslFinal(data))
    <<code:32, _:bytes>> -> parse_unknown_authentication(code)
    _ -> Error(InvalidMessageBody(authentication_byte))
  }
}

/// A code that the protocol defines but with the wrong body is an invalid
/// body. Any other code is a request that the protocol does not define.
fn parse_unknown_authentication(
  code: Int,
) -> Result(BackendMessage(text), ProtocolError) {
  use <- guard(contains(authentication_codes, code), {
    Error(InvalidMessageBody(authentication_byte))
  })
  Error(UnknownAuthenticationRequest(code))
}

fn parse_backend_key_data(
  body: BitArray,
) -> Result(BackendMessage(text), ProtocolError) {
  case body {
    <<process_id:32, secret_key:bytes>> ->
      parse_secret_key_message(process_id, secret_key)
    _ -> Error(InvalidMessageBody(backend_key_data_byte))
  }
}

fn parse_secret_key_message(
  process_id: Int,
  secret_key: BitArray,
) -> Result(BackendMessage(text), ProtocolError) {
  let length = byte_size(secret_key)
  use <- guard(length < 4 || length > 256, {
    Error(InvalidSecretKeyLength(length))
  })
  Ok(BackendKeyData(process_id:, secret_key:))
}

fn parse_negotiate_protocol_version(
  body: BitArray,
) -> Result(BackendMessage(text), ProtocolError) {
  case body {
    <<major:16, minor:16, count:32, names:bytes>> -> {
      use #(options, rest) <- try(
        strings(names, count, negotiate_protocol_version_byte, []),
      )
      parse_end_of_body(
        NegotiateProtocolVersion(major, minor, options),
        rest,
        negotiate_protocol_version_byte,
      )
    }
    _ -> Error(InvalidMessageBody(negotiate_protocol_version_byte))
  }
}

// Queries --------------------------------------------------------------------

fn handle_ready_for_query(
  body: BitArray,
) -> Result(BackendMessage(text), ProtocolError) {
  case body {
    <<status>> -> parse_transaction_status(status) |> map(ReadyForQuery)
    _ -> Error(InvalidMessageBody(ready_for_query_byte))
  }
}

fn parse_transaction_status(
  status: Int,
) -> Result(TransactionStatus, ProtocolError) {
  case <<status>> {
    <<"I">> -> Ok(Idle)
    <<"T">> -> Ok(InTransaction)
    <<"E">> -> Ok(InFailedTransaction)
    _ -> Error(UnknownTransactionStatus(status))
  }
}

fn parse_parameter_descriptions(
  body: BitArray,
) -> Result(BackendMessage(text), ProtocolError) {
  case body {
    <<count:16, type_ids:bytes>> -> {
      use #(parameters, rest) <- try(parse_parameter_types(type_ids, count, []))
      parse_end_of_body(
        ParameterDescriptions(parameters),
        rest,
        parameter_description_byte,
      )
    }
    _ -> Error(InvalidMessageBody(parameter_description_byte))
  }
}

fn parse_parameter_types(
  bytes: BitArray,
  count: Int,
  collected: List(ParameterDescription),
) -> Result(#(List(ParameterDescription), BitArray), ProtocolError) {
  use <- guard(count == 0, Ok(#(reverse(collected), bytes)))
  case bytes {
    <<type_id:32, rest:bytes>> ->
      parse_parameter_types(rest, count - 1, [
        raw.ParameterDescription(type_id),
        ..collected
      ])
    _ -> Error(InvalidMessageBody(parameter_description_byte))
  }
}

fn parse_row_description(
  body: BitArray,
  session_text: SessionText(text),
) -> Result(BackendMessage(text), ProtocolError) {
  case body {
    <<count:16, fields:bytes>> -> {
      use #(columns, rest) <- try(
        parse_result_columns(fields, count, session_text, []),
      )
      parse_end_of_body(RowDescription(columns), rest, row_description_byte)
    }
    _ -> Error(InvalidMessageBody(row_description_byte))
  }
}

fn parse_result_columns(
  bytes: BitArray,
  count: Int,
  session_text: SessionText(text),
  collected: List(ResultColumn(text)),
) -> Result(#(List(ResultColumn(text)), BitArray), ProtocolError) {
  use <- guard(count == 0, Ok(#(reverse(collected), bytes)))
  use #(name, after_name) <- try(parse_text(
    bytes,
    row_description_byte,
    session_text,
  ))
  use #(column, rest) <- try(parse_result_column(name, after_name))
  parse_result_columns(rest, count - 1, session_text, [column, ..collected])
}

fn parse_result_column(
  name: text,
  bytes: BitArray,
) -> Result(#(ResultColumn(text), BitArray), ProtocolError) {
  case bytes {
    <<
      table_id:32,
      column_number:16-signed,
      type_id:32,
      type_size:16-signed,
      type_modifier:32-signed,
      format_code:16,
      rest:bytes,
    >> -> {
      use format <- try(format_from_code(format_code, row_description_byte))
      let column =
        ColumnDescription(
          name:,
          type_id:,
          type_modifier:,
          table_id:,
          column_number:,
        )
      Ok(#(ResultColumn(column:, type_size:, format:), rest))
    }
    _ -> Error(InvalidMessageBody(row_description_byte))
  }
}

fn parse_data_row(
  body: BitArray,
) -> Result(BackendMessage(text), ProtocolError) {
  case body {
    <<count:16, cells:bytes>> -> {
      use #(values, rest) <- try(values(cells, count, data_row_byte, []))
      parse_end_of_body(DataRow(values), rest, data_row_byte)
    }
    _ -> Error(InvalidMessageBody(data_row_byte))
  }
}

fn parse_function_call_response(
  body: BitArray,
) -> Result(BackendMessage(text), ProtocolError) {
  use #(value, rest) <- try(parse_one_value(body, function_call_response_byte))
  parse_end_of_body(
    FunctionCallResponse(value),
    rest,
    function_call_response_byte,
  )
}

/// Reads `count` values, each a 32-bit length and that many bytes, or the
/// length -1 for NULL.
fn values(
  bytes: BitArray,
  count: Int,
  type_byte: Int,
  collected: List(Option(BitArray)),
) -> Result(#(List(Option(BitArray)), BitArray), ProtocolError) {
  use <- guard(count == 0, Ok(#(reverse(collected), bytes)))
  use #(value, rest) <- try(parse_one_value(bytes, type_byte))
  values(rest, count - 1, type_byte, [value, ..collected])
}

fn parse_one_value(
  bytes: BitArray,
  type_byte: Int,
) -> Result(#(Option(BitArray), BitArray), ProtocolError) {
  case bytes {
    <<-1:32-signed, rest:bytes>> -> Ok(#(None, rest))
    <<length:32-signed, value:bytes-size(length), rest:bytes>> if length >= 0 ->
      Ok(#(Some(value), rest))
    _ -> Error(InvalidMessageBody(type_byte))
  }
}

fn copy_response(
  body: BitArray,
  type_byte: Int,
  message: fn(Format, List(Format)) -> BackendMessage(text),
) -> Result(BackendMessage(text), ProtocolError) {
  case body {
    <<format_code:8, count:16, codes:bytes>> -> {
      use format <- try(format_from_code(format_code, type_byte))
      use #(column_codes, rest) <- try(
        parse_int16_list(codes, count, type_byte, []),
      )
      use formats <- try(try_map(column_codes, format_from_code(_, type_byte)))
      parse_end_of_body(message(format, formats), rest, type_byte)
    }
    _ -> Error(InvalidMessageBody(type_byte))
  }
}

fn parse_int16_list(
  bytes: BitArray,
  count: Int,
  type_byte: Int,
  collected: List(Int),
) -> Result(#(List(Int), BitArray), ProtocolError) {
  use <- guard(count == 0, Ok(#(reverse(collected), bytes)))
  case bytes {
    <<code:16, rest:bytes>> ->
      parse_int16_list(rest, count - 1, type_byte, [code, ..collected])
    _ -> Error(InvalidMessageBody(type_byte))
  }
}

fn format_from_code(
  code: Int,
  type_byte: Int,
) -> Result(Format, ProtocolError) {
  case code {
    0 -> Ok(TextFormat)
    1 -> Ok(BinaryFormat)
    _ -> Error(UnknownFormatCode(type_byte, code))
  }
}

// Status, notifications and reports ------------------------------------------

fn parse_parameter_status(
  body: BitArray,
  session_text: SessionText(text),
) -> Result(BackendMessage(text), ProtocolError) {
  use #(name, after_name) <- try(parse_string(body, parameter_status_byte))
  use #(value_bytes, _) <- try(parse_bytes(after_name, parameter_status_byte))
  use <- guard(
    parse_changed_client_encoding(name, value_bytes, session_text),
    Error(ClientEncodingChanged(get_text_with_replacements(value_bytes))),
  )
  use #(value, rest) <- try(parse_text(
    after_name,
    parameter_status_byte,
    session_text,
  ))
  parse_end_of_body(ParameterStatus(name, value), rest, parameter_status_byte)
}

/// Whether the server reports a `client_encoding` other than the one the
/// session starts with. Every text after it would be read in the wrong
/// encoding, so the connection ends, as pgjdbc does by default.
fn parse_changed_client_encoding(
  name: String,
  value: BitArray,
  session_text: SessionText(text),
) -> Bool {
  name == "client_encoding"
  && value != from_string(get_client_encoding(session_text))
}

fn parse_notification_response(
  body: BitArray,
  session_text: SessionText(text),
) -> Result(BackendMessage(text), ProtocolError) {
  case body {
    <<process_id:32, strings:bytes>> -> {
      use #(channel, after_channel) <- try(parse_text(
        strings,
        notification_response_byte,
        session_text,
      ))
      use #(payload, rest) <- try(parse_text(
        after_channel,
        notification_response_byte,
        session_text,
      ))
      parse_end_of_body(
        NotificationResponse(process_id, channel, payload),
        rest,
        notification_response_byte,
      )
    }
    _ -> Error(InvalidMessageBody(notification_response_byte))
  }
}

/// Reads the fields of an ErrorResponse or a NoticeResponse.
fn parse_server_report(
  body: BitArray,
  type_byte: Int,
  session_text: SessionText(text),
) -> Result(ServerReport(text), ProtocolError) {
  use fields <- try(parse_report_fields(body, type_byte, []))
  let texts = list.map(fields, parse_report_text(_, session_text))
  use severity <- try(parse_required_string(fields, severity_code, type_byte))
  use localized_severity <- try(parse_required_field(
    texts,
    localized_severity_code,
    type_byte,
  ))
  use code <- try(parse_required_string(fields, sqlstate_code, type_byte))
  use message <- try(parse_required_field(texts, message_code, type_byte))
  use position <- try(parse_number_field(fields, position_code, type_byte))
  use internal_position <- try(parse_number_field(
    fields,
    internal_position_code,
    type_byte,
  ))
  use line <- try(parse_number_field(fields, line_code, type_byte))
  Ok(ServerReport(
    severity:,
    localized_severity:,
    code:,
    message:,
    detail: parse_optional_field(texts, detail_code),
    hint: parse_optional_field(texts, hint_code),
    position:,
    internal_position:,
    internal_query: parse_optional_field(texts, internal_query_code),
    context: parse_optional_field(texts, context_code),
    schema: parse_optional_field(texts, schema_code),
    table: parse_optional_field(texts, table_code),
    column: parse_optional_field(texts, column_code),
    data_type: parse_optional_field(texts, data_type_code),
    constraint: parse_optional_field(texts, constraint_code),
    file: parse_optional_field(texts, file_code),
    line:,
    routine: parse_optional_field(texts, routine_code),
    other_fields: parse_other_fields(texts),
  ))
}

/// The fields in the order the server sent them: each code byte and the
/// bytes of its value.
fn parse_report_fields(
  bytes: BitArray,
  type_byte: Int,
  collected: List(#(Int, BitArray)),
) -> Result(List(#(Int, BitArray)), ProtocolError) {
  case bytes {
    <<0>> -> Ok(reverse(collected))
    <<code, after_code:bytes>> if code != 0 ->
      parse_report_field(after_code, type_byte, code, collected)
    _ -> Error(InvalidMessageBody(type_byte))
  }
}

/// One report field with its value as a text of the session, read so
/// that a cut character does not lose the report.
fn parse_report_text(
  field: #(Int, BitArray),
  session_text: SessionText(text),
) -> #(Int, text) {
  let #(code, value) = field
  #(code, read_report(session_text, value))
}

fn parse_required_field(
  fields: List(#(Int, value)),
  code: Int,
  type_byte: Int,
) -> Result(value, ProtocolError) {
  key_find(fields, code)
  |> replace_error(MissingReportField(type_byte, code))
}

/// A field that PostgreSQL writes in ASCII, always present.
fn parse_required_string(
  fields: List(#(Int, BitArray)),
  code: Int,
  type_byte: Int,
) -> Result(String, ProtocolError) {
  use value <- try(parse_required_field(fields, code, type_byte))
  to_string(value) |> replace_error(InvalidUtf8(type_byte))
}

fn parse_optional_field(
  fields: List(#(Int, value)),
  code: Int,
) -> Option(value) {
  key_find(fields, code) |> from_result
}

fn parse_number_field(
  fields: List(#(Int, BitArray)),
  code: Int,
  type_byte: Int,
) -> Result(Option(Int), ProtocolError) {
  case key_find(fields, code) {
    Ok(value) -> {
      use text <- try(to_string(value) |> replace_error(InvalidUtf8(type_byte)))
      parse_number(text, code, type_byte)
    }
    Error(Nil) -> Ok(None)
  }
}

fn parse_number(
  text: String,
  code: Int,
  type_byte: Int,
) -> Result(Option(Int), ProtocolError) {
  parse(text)
  |> map(Some)
  |> replace_error(InvalidReportNumber(type_byte, code, text))
}

/// The fields that `ServerReport` has no field of its own for: each field
/// of an unknown code, and each repeat of a known code after its first.
fn parse_other_fields(fields: List(#(Int, text))) -> List(#(Int, text)) {
  let #(_seen, kept) = fold(fields, #(set.new(), []), parse_keep_other_field)
  reverse(kept)
}

fn parse_keep_other_field(
  state: #(Set(Int), List(#(Int, text))),
  field: #(Int, text),
) -> #(Set(Int), List(#(Int, text))) {
  let #(seen, kept) = state
  let #(code, _value) = field
  let first_named =
    contains(named_report_fields, code) && !set.contains(seen, code)
  use <- guard(first_named, #(insert(seen, code), kept))
  #(seen, [field, ..kept])
}

// Strings ---------------------------------------------------------------------

/// Reads a string list that a zero byte ends, as in AuthenticationSASL.
fn parse_string_list(
  bytes: BitArray,
  type_byte: Int,
  collected: List(String),
) -> Result(List(String), ProtocolError) {
  case bytes {
    <<0>> -> Ok(reverse(collected))
    _ -> {
      use #(text, rest) <- try(parse_string(bytes, type_byte))
      parse_string_list(rest, type_byte, [text, ..collected])
    }
  }
}

/// Reads `count` strings.
fn strings(
  bytes: BitArray,
  count: Int,
  type_byte: Int,
  collected: List(String),
) -> Result(#(List(String), BitArray), ProtocolError) {
  use <- guard(count == 0, Ok(#(reverse(collected), bytes)))
  use #(text, rest) <- try(parse_string(bytes, type_byte))
  strings(rest, count - 1, type_byte, [text, ..collected])
}

fn parse_one_string(
  body: BitArray,
  type_byte: Int,
) -> Result(String, ProtocolError) {
  use #(text, rest) <- try(parse_string(body, type_byte))
  parse_end_of_body(text, rest, type_byte)
}

/// Reads a string that a zero byte ends, and gives the bytes after it.
/// The string is UTF-8, as the names and the tags that PostgreSQL writes
/// in ASCII are.
fn parse_string(
  bytes: BitArray,
  type_byte: Int,
) -> Result(#(String, BitArray), ProtocolError) {
  use #(text, rest) <- try(parse_bytes(bytes, type_byte))
  to_string(text)
  |> map(pair.new(_, rest))
  |> replace_error(InvalidUtf8(type_byte))
}

/// Reads a text of the session that a zero byte ends, and gives the bytes
/// after it.
fn parse_text(
  bytes: BitArray,
  type_byte: Int,
  session_text: SessionText(text),
) -> Result(#(text, BitArray), ProtocolError) {
  use #(text, rest) <- try(parse_bytes(bytes, type_byte))
  read(session_text, text)
  |> map(pair.new(_, rest))
  |> replace_error(InvalidUtf8(type_byte))
}

/// Splits the bytes at the first zero byte: the bytes before it, and the
/// bytes after it.
fn parse_bytes(
  bytes: BitArray,
  type_byte: Int,
) -> Result(#(BitArray, BitArray), ProtocolError) {
  find_zero_byte(bytes, 0, type_byte)
}

fn find_zero_byte(
  bytes: BitArray,
  offset: Int,
  type_byte: Int,
) -> Result(#(BitArray, BitArray), ProtocolError) {
  case bytes {
    <<text:bytes-size(offset), 0, rest:bytes>> -> Ok(#(text, rest))
    <<_:bytes-size(offset), _, _:bytes>> ->
      find_zero_byte(bytes, offset + 1, type_byte)
    _ -> Error(InvalidMessageBody(type_byte))
  }
}

// Endings ---------------------------------------------------------------------

fn parse_no_body(
  body: BitArray,
  type_byte: Int,
  message: BackendMessage(text),
) -> Result(BackendMessage(text), ProtocolError) {
  parse_end_of_body(message, body, type_byte)
}

/// The value, when no bytes are left after the last field of the body.
fn parse_end_of_body(
  value: value,
  rest: BitArray,
  type_byte: Int,
) -> Result(value, ProtocolError) {
  case rest {
    <<>> -> Ok(value)
    _ -> Error(InvalidMessageBody(type_byte))
  }
}

fn parse_report_field(
  after_code: BitArray,
  type_byte: Int,
  code: Int,
  collected: List(#(Int, BitArray)),
) {
  use #(value, rest) <- try(parse_bytes(after_code, type_byte))
  parse_report_fields(rest, type_byte, [#(code, value), ..collected])
}
