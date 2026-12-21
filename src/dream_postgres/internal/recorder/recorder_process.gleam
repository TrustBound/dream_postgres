//// The process of a recorder: it keeps the recording, and writes it when a
//// request ends.

import dream_postgres/error.{type Reason, RecordingNotWritten}
import dream_postgres/interceptor.{type Outcome, type Request, Request}
import dream_postgres/internal/recorder/recorded_answer.{
  get_intercepted_copy, take,
}
import dream_postgres/internal/recorder/recorder_state.{
  type Message, type State, AbortedBy, OwnerDown, Save, State, Stop, Take,
}
import dream_postgres/internal/recorder/recording_file.{save_recording}
import dream_postgres/internal/recorder/written_entry.{
  create_secret_free_outcome, get_recorded_request,
}
import dream_postgres/internal/secrets.{type Secrets}
import dream_postgres/raw.{type TypeDescription}
import dream_postgres/recording.{RecordedEntry}
import gleam/erlang/process.{send}
import gleam/list.{reverse}
import gleam/option.{None, Some}
import gleam/otp/actor.{type Next, continue, stop}
import gleam/result.{map_error}

pub fn handle_message(state: State, message: Message) -> Next(State, Message) {
  case message {
    Save(request:, outcome:, types:, secrets:, reply:) -> {
      let #(saved, state) = save_copy(state, request, outcome, types, secrets)
      send(reply, saved)
      continue(state)
    }
    Take(request:, secrets:, reply:) -> {
      let #(outcome, state) = take(state, request, secrets)
      send(reply, outcome)
      continue(state)
    }
    AbortedBy(reply:) -> {
      send(reply, state.aborted_by)
      continue(state)
    }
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
  case entry {
    Ok(Some(entry)) -> {
      let saved = [entry, ..state.saved]
      #(
        save_recording(state.path, reverse(saved))
          |> map_error(RecordingNotWritten(state.path, _)),
        State(..state, saved:),
      )
    }
    Ok(None) -> #(Ok(Nil), state)
    Error(reason) -> #(Error(reason), state)
  }
}
