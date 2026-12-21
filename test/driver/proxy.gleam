//// A test proxy between a connection process and a driver server (see
//// `driver_proxy_ffi.erl`). A test uses it to break the connection on
//// purpose: it closes or resets the client socket, answers the client in
//// place of the server, stops listening, sends the client bytes as if
//// the server sent them, or keeps the client's bytes from the server.

/// Tracks the final application callback in a COPY test.
pub type WriteWatch

/// An observer of the next COPY through the proxy.
pub type CopyWatch

/// One request and response on an authenticated connection.
pub type Exchange {
  /// Parse, describe the statement and sync, possibly after closing a statement.
  Prepare(BitArray)
  /// Close after receiving the complete Parse, Describe and Sync batch.
  ClosePrepare(named: Bool)
  /// Bind a portal, execute and sync.
  Execute(BitArray)
  /// One simple query.
  Simple(BitArray)
  /// Send an error while a COPY is still in progress.
  CopyReply(BitArray)
  /// Check one message with no following Sync in the simple protocol.
  CheckSingle(BitArray, BitArray)
  /// Send ParseComplete and defer the rest of the response.
  SplitPrepare(BitArray, BitArray)
  /// Reject bytes sent before the peer authorizes the next stage.
  QuietCopy(BitArray)
  /// Receive the CancelRequest separately before the next COPY reply.
  CopyCancel(BitArray, BitArray)
  /// Reply with an error after the first data frame of a blocked write.
  RejectWrite(WriteWatch, BitArray, BitArray)
  /// Close an evicted statement before parsing a replacement.
  Closing(BitArray)
  /// A statement run through an unnamed portal.
  Portal(BitArray)
  /// Close only after receiving the complete unnamed portal request.
  ClosePortal
  /// Verify all bytes from the start of the batch through Query or Sync.
  CheckFrames(expected: BitArray, reply: BitArray)
  /// Observe the exact simple query of the pool health check.
  CheckHealth(BitArray)
  /// Interrupt the health check after receiving the expected SQL.
  CloseHealth
  /// Verify parameter formats, bytes and result formats in Bind.
  Bind(BitArray, BitArray)
  /// Check the exact process ID and secret sent on a fresh socket.
  CancelKey(BitArray, BitArray)
  /// Wait for the separate CancelRequest before returning an error.
  Cancel(Int, BitArray)
  /// Verify Parse, Bind, Execute and Sync and return the COPY TO rows.
  Export(CopyWatch, BitArray)
  /// Read COPY FROM data until CopyDone and a second Sync.
  Import(CopyWatch, BitArray, BitArray)
}

/// A pending sequence of requests.
pub type Script

/// A pending observation of the next Bind message.
pub type BindWatch

/// A running proxy.
pub type Proxy

/// A watch on the client side of a proxy, made before the client ends.
pub type ClientEndWatch

/// The bytes that a frozen proxy keeps from its client.
pub type KeptBytes

/// Starts a proxy to the server on `server_port`, and gives the port that
/// the client connects to. Gives the reason when the proxy cannot listen.
@external(erlang, "driver_proxy_ffi", "start")
pub fn start_proxy(server_port: Int) -> Result(#(Int, Proxy), String)

/// Sends `bytes` to the client as if the server sent them.
@external(erlang, "driver_proxy_ffi", "inject")
pub fn inject(proxy: Proxy, bytes: BitArray) -> Nil

/// Closes the client socket, as a network close.
@external(erlang, "driver_proxy_ffi", "close_client")
pub fn close_client(proxy: Proxy) -> Nil

/// Resets the client socket, as a network reset.
@external(erlang, "driver_proxy_ffi", "reset_client")
pub fn reset_client(proxy: Proxy) -> Nil

/// Keeps the next bytes from the client away from the server, answers them
/// with `bytes`, and then reads nothing more from the client, so the
/// client's send queue fills.
@external(erlang, "driver_proxy_ffi", "answer_next_request")
pub fn answer_next_request(proxy: Proxy, bytes: BitArray) -> Nil

/// Closes the listening socket, so a new connect to the proxy is refused,
/// and the session goes on.
@external(erlang, "driver_proxy_ffi", "stop_listening")
pub fn stop_listening(proxy: Proxy) -> Nil

/// Keeps each byte that the client of now sends, and sends nothing of it
/// to the server, as a network that drops the client's packets. A client
/// that connects after it is not frozen.
@external(erlang, "driver_proxy_ffi", "freeze")
pub fn freeze(proxy: Proxy) -> KeptBytes

/// Waits for the next bytes that a frozen proxy kept, and gives them, or
/// an error after 5 seconds.
@external(erlang, "driver_proxy_ffi", "next_kept")
pub fn next_kept(kept: KeptBytes) -> Result(BitArray, String)

/// Starts to watch for the end of the client.
@external(erlang, "driver_proxy_ffi", "watch_client_end")
pub fn watch_client_end(proxy: Proxy) -> ClientEndWatch

/// Waits for the client to close, and gives the last bytes it sent.
@external(erlang, "driver_proxy_ffi", "client_end")
pub fn client_end(watch: ClientEndWatch) -> BitArray

/// Ends the proxy and closes its sockets, so the server ends the session
/// also after `stop_reading`. A test stops each proxy that it starts.
@external(erlang, "driver_proxy_ffi", "stop")
pub fn stop_proxy(proxy: Proxy) -> Nil

/// Observe the next Bind after authentication on a plain connection.
@external(erlang, "driver_proxy_ffi", "watch_bind")
pub fn watch_bind(proxy: Proxy) -> BindWatch

/// Read the formats and parameters following the two names in Bind.
@external(erlang, "driver_proxy_ffi", "read_bind")
pub fn read_bind(watch: BindWatch) -> Result(BitArray, String)

/// Answer the next requests locally after the real login and catalog warmup.
@external(erlang, "driver_proxy_ffi", "script")
pub fn start_script(proxy: Proxy, steps: List(Exchange)) -> Script

/// Require that every request arrived as expected.
@external(erlang, "driver_proxy_ffi", "finish_script")
pub fn finish_script(script: Script) -> Result(Nil, String)

/// Capture COPY SQL or data in the process that starts the script.
@external(erlang, "driver_script_ffi", "watch")
pub fn watch_copy() -> CopyWatch

/// Wait for the proxy to report the SQL or CopyData.
@external(erlang, "driver_script_ffi", "read_copy")
pub fn read_copy(watch: CopyWatch) -> Result(BitArray, String)

/// Start watching the caller of a multi-row COPY.
@external(erlang, "driver_script_ffi", "watch_write")
pub fn watch_write() -> WriteWatch

/// Signal that the application has begun its final row.
@external(erlang, "driver_script_ffi", "mark_last_row")
pub fn mark_last_row(watch: WriteWatch) -> Nil
