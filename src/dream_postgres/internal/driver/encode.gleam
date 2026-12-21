//// Writes the messages that the client sends to PostgreSQL as bytes.
////
//// `encode` is a pure function: it gives the bytes of one message and
//// touches no socket. Each layout is the one of the PostgreSQL
//// documentation, chapter "Frontend/Backend Protocol", section "Message
//// Formats". A value that the layout cannot hold, such as a zero byte in a
//// string or a 70000-item list, is a `RequestFault`, never a wrong message.
//// The messages of the login are not here: `login.encode_login_message`
//// writes them, and it cannot fail.
////
//// This module is internal to Dream Postgres.

import dream_postgres/error.{
  type RequestFault, MessageTooLong, NumberOutOfRange, SecretKeyLengthOutOfRange,
  TooManyItems, ZeroByteInString,
}
import dream_postgres/internal/driver/message.{
  type Format, type FrontendMessage, type Target, BinaryFormat, Bind,
  CancelRequest, Close, CopyData, CopyDone, CopyFail, Describe, Execute, Flush,
  FunctionCall, Parse, Portal, Query, Statement, Sync, Terminate, TextFormat,
}
import dream_postgres/internal/driver/session_text.{type SessionText, write}
import dream_postgres/raw.{type Cell, Binary, Null, Text}
import gleam/bit_array.{byte_size, concat}
import gleam/bool.{guard}
import gleam/bytes_tree.{
  type BytesTree, append, byte_size as tree_size, concat as join, from_bit_array,
  prepend, to_bit_array,
}
import gleam/list.{length, try_map}
import gleam/result.{map, map_error, try}

/// The largest count that a 16-bit count field holds.
const largest_count = 65_535

/// The largest length that a 32-bit length field holds.
const largest_length = 2_147_483_647

/// The largest unsigned 32-bit number: the largest object ID.
const largest_unsigned_32 = 4_294_967_295

/// The request code of an SslRequest: 1234 and 5679 in two 16-bit halves.
const ssl_request_code = 80_877_103

/// The request code of a CancelRequest: 1234 and 5678.
const cancel_request_code = 80_877_102

/// Writes one frontend message as the bytes to send.
///
/// ## Parameters
///
/// - `message`: the message to write
/// - `session_text`: how the session writes the SQL texts of the message
///
/// ## Returns
///
/// - `Ok(bytes)`: the whole message, with its type byte and its length
/// - `Error(RequestFault)`: a field holds a value that does not fit in its
///   place in the message
pub fn encode(
  message: FrontendMessage(text),
  session_text: SessionText(text),
) -> Result(BitArray, RequestFault) {
  case message {
    CancelRequest(process_id:, secret_key:) ->
      serialize_cancel_request(process_id, secret_key)
    Parse(statement:, query:, parameter_type_ids:) ->
      parse(statement, query, parameter_type_ids, session_text)
    Bind(portal:, statement:, parameters:, result_formats:) ->
      bind(portal, statement, parameters, result_formats)
    Describe(target:) -> serialize_target_message("D", target)
    Execute(portal:, row_limit:) -> execute(portal, row_limit)
    Sync -> Ok(sync())
    Flush -> Ok(<<"H", 4:32>>)
    Close(target:) -> serialize_target_message("C", target)
    Query(query:) -> serialize_binding(session_text, query)
    FunctionCall(function_id:, arguments:, result_format:) ->
      serialize_function_call(function_id, arguments, result_format)
    CopyData(data:) -> framed(data, "d")
    CopyDone -> Ok(copy_done())
    CopyFail(message:) -> serialize_string_message("f", "message", message)
    Terminate -> Ok(terminate())
  }
}

/// The bytes of an SSLRequest. It has no field, so it cannot fail, and the
/// transport sends it without a `Result`.
///
/// ## Returns
///
/// The eight bytes of the SSLRequest.
pub fn ssl_request() -> BitArray {
  <<8:32, ssl_request_code:32>>
}

/// The bytes of a Sync. It has no field, so it cannot fail.
///
/// ## Returns
///
/// The five bytes of the Sync.
pub fn sync() -> BitArray {
  <<"S", 4:32>>
}

/// The bytes of a CopyDone. It has no field, so it cannot fail.
///
/// ## Returns
///
/// The five bytes of the CopyDone.
pub fn copy_done() -> BitArray {
  <<"c", 4:32>>
}

/// The reason in the CopyFail that refuses a COPY. The server puts it in
/// its 57014 error.
pub const copy_refusal_reason = "COPY is not supported by this step"

/// The bytes of the CopyFail that refuses a COPY, with
/// `copy_refusal_reason`. Its text has no zero byte, so it cannot fail.
///
/// ## Returns
///
/// The bytes of the CopyFail.
pub fn copy_refusal() -> BitArray {
  let body = <<copy_refusal_reason:utf8, 0>>
  <<"f", { byte_size(body) + 4 }:32, body:bits>>
}

/// The reason in the CopyFail that abandons a `COPY ... FROM STDIN`: the
/// app's function failed, its caller left, or the deadline passed. The
/// server puts it in its 57014 error.
pub const copy_abandon_reason = "the client abandoned the COPY"

/// The bytes of the CopyFail that abandons a COPY, with
/// `copy_abandon_reason`. Its text has no zero byte, so it cannot fail.
///
/// ## Returns
///
/// The bytes of the CopyFail.
pub fn copy_abandonment() -> BitArray {
  let body = <<copy_abandon_reason:utf8, 0>>
  <<"f", { byte_size(body) + 4 }:32, body:bits>>
}

/// The largest data of one CopyData that `copy_data_messages` writes.
pub const copy_data_piece_limit = 65_536

/// The bytes of the CopyData messages that carry `data` in a
/// `COPY ... FROM STDIN`: one message for each piece of at most
/// `copy_data_piece_limit` bytes, in order. The server joins the pieces,
/// because the boundaries of CopyData messages need not match the rows. A
/// piece is never longer than a length field holds, so it cannot fail.
///
/// ## Parameters
///
/// - `data`: bytes of the COPY data stream, in the format of the COPY
///
/// ## Returns
///
/// The bytes of the messages, or no bytes for empty data.
pub fn copy_data_messages(data: BitArray) -> BitArray {
  copy_data_pieces(data, <<>>)
}

/// The bytes of a Terminate. It has no field, so it cannot fail.
///
/// ## Returns
///
/// The five bytes of the Terminate.
pub fn terminate() -> BitArray {
  <<"X", 4:32>>
}

/// Writes a 32-bit length field: of a whole message, or of one value of a
/// Bind, a FunctionCall or a SASLInitialResponse. The protocol reads it as
/// a signed number, so the largest length is 2147483647.
///
/// ## Parameters
///
/// - `byte_count`: the length to write
///
/// ## Returns
///
/// - `Ok(bytes)`: the four bytes of the length
/// - `Error(byte_count)`: the length is above 2147483647, so it is the
///   only failure and the error is the length itself
pub fn serialize_length_field(byte_count: Int) -> Result(BitArray, Int) {
  use <- guard(byte_count > largest_length, Error(byte_count))
  Ok(<<byte_count:32>>)
}

fn copy_data_pieces(data: BitArray, written: BitArray) -> BitArray {
  case data {
    <<>> -> written
    <<piece:bytes-size(copy_data_piece_limit), rest:bits>> ->
      copy_data_pieces(rest, <<written:bits, copy_data_message(piece):bits>>)
    last -> <<written:bits, copy_data_message(last):bits>>
  }
}

fn copy_data_message(piece: BitArray) -> BitArray {
  <<"d", { byte_size(piece) + 4 }:32, piece:bits>>
}

fn serialize_cancel_request(
  process_id: Int,
  secret_key: BitArray,
) -> Result(BitArray, RequestFault) {
  use process <- try(serialize_unsigned_32("process_id", process_id))
  let key_length = byte_size(secret_key)
  let wrong_length = key_length < 4 || key_length > 256
  use <- guard(wrong_length, Error(SecretKeyLengthOutOfRange(key_length)))
  unframed(<<cancel_request_code:32, process:bits, secret_key:bits>>)
}

fn parse(
  statement: String,
  query: text,
  parameter_type_ids: List(Int),
  session_text: SessionText(text),
) -> Result(BitArray, RequestFault) {
  use name <- try(serialize_string_field("statement", statement))
  use text <- try(serialize_text_field(session_text, "query", query))
  use count <- try(count_field("parameter_type_ids", parameter_type_ids))
  use type_ids <- try(try_map(parameter_type_ids, serialize_object_id))
  framed(<<name:bits, text:bits, count:bits, concat(type_ids):bits>>, "P")
}

fn bind(
  portal: String,
  statement: String,
  parameters: List(Cell),
  result_formats: List(Format),
) -> Result(BitArray, RequestFault) {
  use portal_name <- try(serialize_string_field("portal", portal))
  use statement_name <- try(serialize_string_field("statement", statement))
  use values <- try(cells("parameters", parameters))
  use formats <- try(format_codes("result_formats", result_formats))
  values
  |> prepend(statement_name)
  |> prepend(portal_name)
  |> append(formats)
  |> serialize_frame_values("B")
}

fn serialize_function_call(
  function_id: Int,
  arguments: List(Cell),
  result_format: Format,
) -> Result(BitArray, RequestFault) {
  use function <- try(serialize_object_id(function_id))
  use values <- try(cells("arguments", arguments))
  values
  |> prepend(function)
  |> append(<<format_code(result_format):16>>)
  |> serialize_frame_values("F")
}

/// Validate the aggregate length before copying any parameter payload.
/// Reusing a few large binaries can otherwise cause a multi-gigabyte
/// allocation even when the frame cannot be sent.
fn serialize_frame_values(
  body: BytesTree,
  tag: String,
) -> Result(BitArray, RequestFault) {
  use size <- map(serialize_encoded_length(tree_size(body) + 4))
  body |> prepend(<<tag:utf8, size:bits>>) |> to_bit_array
}

/// The format codes of the cells, one for each, then their count and their
/// values: the layout that Bind and FunctionCall share.
fn cells(field: String, values: List(Cell)) -> Result(BytesTree, RequestFault) {
  use count <- try(count_field(field, values))
  use bodies <- map(try_map(values, serialize_cell_value))
  let codes = list.map(values, serialize_cell_format_code)
  bodies
  |> join
  |> prepend(count)
  |> prepend(concat(codes))
  |> prepend(count)
}

fn serialize_cell_format_code(value: Cell) -> BitArray {
  case value {
    Binary(_) -> <<1:16>>
    Text(_) | Null -> <<0:16>>
  }
}

/// A value with its 32-bit length, or the length -1 for NULL.
fn serialize_cell_value(value: Cell) -> Result(BytesTree, RequestFault) {
  case value {
    Binary(bytes:) | Text(bytes:) -> {
      use size <- map(serialize_encoded_length(byte_size(bytes)))
      from_bit_array(bytes) |> prepend(size)
    }
    Null -> Ok(from_bit_array(<<-1:32>>))
  }
}

fn format_codes(
  field: String,
  formats: List(Format),
) -> Result(BitArray, RequestFault) {
  use count <- map(count_field(field, formats))
  let codes = list.map(formats, format_code_bytes)
  <<count:bits, concat(codes):bits>>
}

fn format_code_bytes(format: Format) -> BitArray {
  <<format_code(format):16>>
}

fn format_code(format: Format) -> Int {
  case format {
    TextFormat -> 0
    BinaryFormat -> 1
  }
}

fn serialize_target_message(
  type_byte: String,
  target: Target,
) -> Result(BitArray, RequestFault) {
  let #(kind, field, name) = case target {
    Statement(name:) -> #("S", "statement", name)
    Portal(name:) -> #("P", "portal", name)
  }
  use name_field <- try(serialize_string_field(field, name))
  framed(<<kind:utf8, name_field:bits>>, type_byte)
}

fn execute(portal: String, row_limit: Int) -> Result(BitArray, RequestFault) {
  use name <- try(serialize_string_field("portal", portal))
  let wrong_limit = row_limit < 0 || row_limit > largest_length
  use <- guard(wrong_limit, Error(NumberOutOfRange("row_limit", row_limit)))
  framed(<<name:bits, row_limit:32>>, "E")
}

fn serialize_string_message(
  type_byte: String,
  field: String,
  text: String,
) -> Result(BitArray, RequestFault) {
  use body <- try(serialize_string_field(field, text))
  framed(body, type_byte)
}

/// A string as the protocol writes it: its UTF-8 bytes and a zero byte.
fn serialize_string_field(
  field: String,
  text: String,
) -> Result(BitArray, RequestFault) {
  serialize_bytes_field(field, <<text:utf8>>)
}

/// A text of the session as the protocol writes it: the bytes that the
/// session writes for it and a zero byte.
fn serialize_text_field(
  session_text: SessionText(text),
  field: String,
  text: text,
) -> Result(BitArray, RequestFault) {
  serialize_bytes_field(field, write(session_text, text))
}

/// Bytes with a zero byte after them, or an error when they hold a zero
/// byte, which would end the field early.
fn serialize_bytes_field(
  field: String,
  bytes: BitArray,
) -> Result(BitArray, RequestFault) {
  use <- guard(has_zero_byte(bytes), Error(ZeroByteInString(field)))
  Ok(<<bytes:bits, 0>>)
}

fn has_zero_byte(bytes: BitArray) -> Bool {
  case bytes {
    <<0, _:bytes>> -> True
    <<_, rest:bytes>> -> has_zero_byte(rest)
    _ -> False
  }
}

fn count_field(
  field: String,
  items: List(a),
) -> Result(BitArray, RequestFault) {
  let count = length(items)
  use <- guard(count > largest_count, Error(TooManyItems(field, count)))
  Ok(<<count:16>>)
}

fn serialize_object_id(id: Int) -> Result(BitArray, RequestFault) {
  serialize_unsigned_32("object id", id)
}

fn serialize_unsigned_32(
  field: String,
  value: Int,
) -> Result(BitArray, RequestFault) {
  let out_of_range = value < 0 || value > largest_unsigned_32
  use <- guard(out_of_range, Error(NumberOutOfRange(field, value)))
  Ok(<<value:32>>)
}

/// A message with a type byte: the byte, the length, the body.
fn framed(body: BitArray, type_byte: String) -> Result(BitArray, RequestFault) {
  use serialize_length_field <- map(serialize_message_length(body))
  <<type_byte:utf8, serialize_length_field:bits, body:bits>>
}

/// A message without a type byte, as the first messages of a connection
/// are: the length, then the body.
fn unframed(body: BitArray) -> Result(BitArray, RequestFault) {
  use serialize_length_field <- map(serialize_message_length(body))
  <<serialize_length_field:bits, body:bits>>
}

/// The length field counts itself and the body, not the type byte.
fn serialize_message_length(body: BitArray) -> Result(BitArray, RequestFault) {
  serialize_encoded_length(byte_size(body) + 4)
}

fn serialize_encoded_length(byte_count: Int) -> Result(BitArray, RequestFault) {
  serialize_length_field(byte_count) |> map_error(MessageTooLong)
}

fn serialize_binding(session_text: SessionText(text), query: text) {
  use body <- try(serialize_text_field(session_text, "query", query))
  framed(body, "Q")
}
