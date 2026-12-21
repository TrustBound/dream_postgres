//// The fallback for terms a local server cannot send as an OS error.

import dream_postgres/internal/driver/transport.{type SocketFailure}
import gleam/dynamic.{type Dynamic}

/// The transport FFI's reading of the reason of a failed socket call.
@external(erlang, "dream_postgres_transport_ffi", "failure")
pub fn socket_failure(reason: Dynamic) -> SocketFailure
