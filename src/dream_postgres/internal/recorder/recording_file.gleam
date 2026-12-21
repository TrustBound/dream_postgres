//// The recording file: reading it from disk and writing it to disk.

import dream_postgres/error.{type Reason, RecordingNotDecoded, RecordingNotRead}
import dream_postgres/posix.{type Posix}
import dream_postgres/recording.{
  type RecordedEntry, Recording, format_recording, parse_recording,
}
import gleam/json.{type DecodeError}
import gleam/result.{map, map_error, try}

pub fn write_recording(
  path: String,
  entries: List(RecordedEntry),
) -> Result(Nil, Posix) {
  write_file(path, <<format_recording(Recording(entries:)):utf8>>)
}

pub fn read_recording(path: String) -> Result(List(RecordedEntry), Reason) {
  use bytes <- try(read_file(path) |> map_error(RecordingNotRead(path, _)))
  parse_recording(bytes)
  |> map(fn(read) { read.entries })
  |> map_error(fn(decode_error: DecodeError) {
    RecordingNotDecoded(path:, reason: decode_error)
  })
}

@external(erlang, "dream_postgres_recorder_ffi", "is_file")
pub fn is_file(path: String) -> Bool

@external(erlang, "dream_postgres_recorder_ffi", "write_file")
fn write_file(path: String, bytes: BitArray) -> Result(Nil, Posix)

@external(erlang, "dream_postgres_recorder_ffi", "read_file")
fn read_file(path: String) -> Result(BitArray, Posix)
