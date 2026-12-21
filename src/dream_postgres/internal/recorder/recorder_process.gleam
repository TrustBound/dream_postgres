//// The process of a recorder: it keeps the recording, and writes it when a
//// request ends.

import dream_postgres/error.{type Reason, type ServerError, RecordingNotWritten}
import dream_postgres/interceptor.{
  type Answer, type Outcome, type Request, Request,
}
import dream_postgres/internal/recorder/recorded_answer.{
  get_intercepted_copy, take,
}
import dream_postgres/internal/recorder/recorder_state.{
  type Message, type State, AbortedBy, OwnerDown, Save, State, Stop, Take,
}
import dream_postgres/internal/recorder/recording_file.{save_recording}
import dream_postgres/internal/recorder/secrets.{type Secrets}
import dream_postgres/internal/recorder/written_entry.{
  create_secret_free_outcome, get_recorded_request,
}
import dream_postgres/raw.{type TypeDescription}
import dream_postgres/recording.{RecordedEntry}
import gleam/erlang/process.{type Subject, send}
import gleam/list.{reverse}
import gleam/option.{type Option, None, Some}
import gleam/otp/actor.{type Next, continue, stop}
import gleam/result.{map_error}

pub fn handle_message(state: State, message: Message) -> Next(State, Message) {
  case message {
    Save(request:, outcome:, types:, secrets:, reply:) ->
      save_and_reply(state, request, outcome, types, secrets, reply)
    Take(request:, secrets:, reply:) ->
      take_and_reply(state, request, secrets, reply)
    AbortedBy(reply:) -> send_abort_reason(reply, state)
    Stop | OwnerDown -> stop()
  }
}

// Saves the copy of a request with its outcome: the secrets first, then
// the interceptors of the recorder. A request that PostgreSQL did not
// answer is not saved.
fn save_copy(
  state: State,
  copy: Request,
  outcome: Outcome,
  types: List(TypeDescription),
  secrets: Secrets,
) -> #(Result(Nil, Reason), State) {
  let entry = {
    use secret_free <- result.map(create_secret_free_outcome(secrets, outcome))
    let #(final_request, final_outcome) =
      get_intercepted_copy(
        state.interceptors,
        Request(..copy, sql: secrets.apply_text_replacements(secrets, copy.sql)),
        secret_free,
      )
    get_recorded_request(final_request, final_outcome, types)
    |> option.map(RecordedEntry(key: state.key(final_request), request: _))
  }
  handle_saved_entry(entry, state)
}

fn save_and_reply(
  state: State,
  request: Request,
  outcome: Result(Answer, Reason),
  types: List(TypeDescription),
  secrets: Secrets,
  reply: Subject(Result(Nil, Reason)),
) {
  let #(saved, state) = save_copy(state, request, outcome, types, secrets)
  send(reply, saved)
  continue(state)
}

fn take_and_reply(
  state: State,
  request: Request,
  secrets: Secrets,
  reply: Subject(Result(Answer, Reason)),
) {
  let #(outcome, state) = take(state, request, secrets)
  send(reply, outcome)
  continue(state)
}

fn send_abort_reason(reply: Subject(Option(ServerError)), state: State) {
  send(reply, state.aborted_by)
  continue(state)
}

fn add_saved_entry(entry: recording.RecordedEntry, state: State) {
  let saved = [entry, ..state.saved]
  #(
    save_recording(state.path, reverse(saved))
      |> map_error(RecordingNotWritten(state.path, _)),
    State(..state, saved:),
  )
}

fn handle_saved_entry(
  entry: Result(Option(recording.RecordedEntry), Reason),
  state: State,
) {
  case entry {
    Ok(Some(entry)) -> add_saved_entry(entry, state)
    Ok(None) -> #(Ok(Nil), state)
    Error(reason) -> #(Error(reason), state)
  }
}
