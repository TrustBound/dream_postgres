//// The CopyData of a COPY: a chunk from the caller to the socket for a COPY
//// FROM STDIN, and the next row to the caller for a COPY TO STDOUT.

import dream_postgres/internal/driver/connection/copy_exchange.{
  type CopySession, type EndedCopy, CopySession, EndedCopy,
}
import dream_postgres/internal/driver/connection/copy_process.{
  create_chunk_answer, get_running_copy, handle_chunk_refusal,
}
import dream_postgres/internal/driver/connection/reconnection.{run_loss_delivery}
import dream_postgres/internal/driver/connection/reply.{type ReplyTo, reply}
import dream_postgres/internal/driver/connection/request_deadline.{
  has_deadline_passed,
}
import dream_postgres/internal/driver/connection/request_failure.{
  type ChunkError,
}
import dream_postgres/internal/driver/connection/running_request.{
  handle_messages, handle_write_failure,
}
import dream_postgres/internal/driver/connection/socket_messages.{
  load_next_message,
}
import dream_postgres/internal/driver/connection/state.{
  type State, Open, RunningCopy,
}
import dream_postgres/internal/driver/query/copy_step.{
  type CopyState, copy_data, is_copy_data_allowed,
}
import dream_postgres/internal/driver/transport.{
  type Connection, type SendError, send,
}
import gleam/erlang/reference.{type Reference}
import gleam/option.{Some}

/// The caller took the row that the process pushed: the process reads on.
/// A row taken after the process stopped the COPY, or after its end,
/// changes nothing.
pub fn parse_row(state: State(text), id: Reference) -> State(text) {
  case state.running {
    Some(RunningCopy(state: copy_state, session:))
      if session.id == id && session.row_pushed
    ->
      get_running_copy(
        state,
        copy_state,
        CopySession(..session, row_pushed: False),
      )
      |> parse_on
    _ -> state
  }
}

/// Reads the messages that came while the process waited for the caller
/// to take a row, and asks the socket for more.
pub fn parse_on(state: State(text)) -> State(text) {
  state |> handle_messages |> load_next_message
}

/// A chunk of the caller of a COPY: of the COPY that runs, of the one
/// whose caller did not finish its side yet, or of one that is over. Each
/// chunk gets an answer.
pub fn handle_chunk_received(
  state: State(text),
  id: Reference,
  chunk: BitArray,
  reply_to: ReplyTo(Result(Nil, ChunkError(text))),
) -> State(text) {
  case state.running, state.copy, state.link {
    Some(RunningCopy(state: copy_state, session:)), _, Open(socket:, ..)
      if session.id == id
    -> get_send_copy_chunk(state, copy_state, session, chunk, reply_to, socket)
    // Only an earlier failure has more information than CopyNotRunning.
    // A successfully completed stream refuses late data like any other
    // stream that is no longer active.
    _, Some(EndedCopy(result: Error(_), ..) as ended), _ if ended.id == id ->
      handle_chunk_answer(reply_to, ended, state)
    _, _, _ -> handle_refused_chunk(reply_to, state)
  }
}

/// Sends a chunk while the server reads data and the deadline did not
/// pass, and answers when it went to the socket. Else the chunk waits for
/// the end of the COPY, which is its answer.
fn get_send_copy_chunk(
  state: State(text),
  copy_state: CopyState(text),
  session: CopySession(text),
  chunk: BitArray,
  reply_to: ReplyTo(Result(Nil, ChunkError(text))),
  socket: Connection,
) -> State(text) {
  let waiting =
    get_running_copy(
      state,
      copy_state,
      CopySession(..session, waiting_chunks: [
        reply_to,
        ..session.waiting_chunks
      ]),
    )
  case is_writable_copy(copy_state, state) {
    True ->
      send(copy_data(chunk), socket)
      |> handle_chunk_sent(state, waiting, reply_to, _, socket)
    False -> waiting
  }
}

/// Answers a chunk that went to the socket. A send that failed loses the
/// connection, and the waiting chunk gets the loss.
fn handle_chunk_sent(
  state: State(text),
  waiting: State(text),
  reply_to: ReplyTo(Result(Nil, ChunkError(text))),
  sent: Result(Nil, SendError),
  socket: Connection,
) -> State(text) {
  case sent {
    Ok(Nil) -> {
      reply(reply_to, Ok(Nil))
      state
    }
    Error(error) ->
      handle_write_failure(waiting, run_loss_delivery(error), socket)
  }
}

fn handle_chunk_answer(
  reply_to: ReplyTo(Result(Nil, ChunkError(text))),
  ended: EndedCopy(text),
  state: State(text),
) {
  reply(reply_to, create_chunk_answer(ended.result))
  state
}

fn handle_refused_chunk(
  reply_to: ReplyTo(Result(Nil, ChunkError(text))),
  state: State(text),
) {
  handle_chunk_refusal(reply_to)
  state
}

fn is_writable_copy(copy_state: CopyState(text), state: State(text)) -> Bool {
  is_copy_data_allowed(copy_state) && !has_deadline_passed(state)
}
