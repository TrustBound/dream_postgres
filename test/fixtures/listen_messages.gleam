//// Waits for the messages of a subscription and for the end of a
//// listener, for the listener tests.

import gleam/erlang/process.{
  type Down, type Monitor, type Subject, new_selector, receive,
  select_specific_monitor, selector_receive,
}
import gleam/int.{to_string}
import gleam/list.{repeat, try_map}

/// The next `count` messages of the subject, in order, each within
/// `milliseconds`.
///
/// ## Example
///
/// ```gleam
/// listen_messages.receive_messages(messages, count: 2, within: 5000)
/// // -> Ok([NotListening, Listening("jobs")])
/// ```
pub fn receive_messages(
  subject: Subject(message),
  count count: Int,
  within milliseconds: Int,
) -> Result(List(message), String) {
  repeat(Nil, count)
  |> try_map(fn(_position) {
    receive(subject, milliseconds)
    |> result_or_timeout(milliseconds)
  })
}

/// Waits for the `Down` of the monitor, at most `milliseconds`.
///
/// ## Example
///
/// ```gleam
/// listen_messages.wait_for_down(monitor, within: 5000)
/// // -> Ok(Nil)
/// ```
pub fn wait_for_down(
  monitor: Monitor,
  within milliseconds: Int,
) -> Result(Nil, String) {
  new_selector()
  |> select_specific_monitor(monitor, ended)
  |> selector_receive(milliseconds)
  |> result_or_timeout(milliseconds)
}

fn result_or_timeout(
  received: Result(message, Nil),
  milliseconds: Int,
) -> Result(message, String) {
  case received {
    Ok(message) -> Ok(message)
    Error(Nil) ->
      Error("no message within " <> to_string(milliseconds) <> " ms")
  }
}

fn ended(_down: Down) -> Nil {
  Nil
}
