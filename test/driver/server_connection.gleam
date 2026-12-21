//// Start application calls from short-lived processes owned by a test.
//// Callers can wait for a result or terminate an owner independently of
//// the public session it opened.

import gleam/erlang/process.{
  type Pid, type Subject, new_subject, receive, send, spawn_unlinked, trap_exits,
}
import gleam/result.{map_error, replace}

/// The result subject and the process running an application call.
pub type Caller(answer) {
  /// A caller created by this test.
  Caller(answers: Subject(answer), pid: Pid)
}

/// Start an independent application caller.
pub fn start_caller(call: fn() -> answer) -> Caller(answer) {
  let answers = new_subject()
  let pid = spawn_unlinked(fn() { send(answers, call()) })
  Caller(answers:, pid:)
}

/// Starts a process, not linked to the test, that makes `call` and sends
/// the answer back, and waits until the call is about to start. An error
/// after 5 seconds.
pub fn start_announced_caller(
  call: fn() -> answer,
) -> Result(Caller(answer), String) {
  let calling = new_subject()
  let caller = start_caller(fn() { announce_and_call(call, calling) })
  receive(calling, 5000)
  |> replace(caller)
  |> map_error(fn(_timeout) { "the caller did not start within 5 seconds" })
}

/// The answer of the caller, or an error after 5 seconds.
pub fn caller_answer(caller: Caller(answer)) -> Result(answer, String) {
  receive(caller.answers, 5000)
  |> map_error(fn(_timeout) { "the caller gave no answer within 5 seconds" })
}

/// Run startup in a process that exits as soon as it returns the value.
pub fn start_in_ended_owner(start: fn() -> answer) -> Result(answer, String) {
  let answers = new_subject()
  spawn_unlinked(fn() { owner_body(start, answers) })
  receive(answers, 5000)
  |> map_error(fn(_timeout) { "the owner gave no answer within 5 seconds" })
}

fn owner_body(start: fn() -> answer, answers: Subject(answer)) -> Nil {
  trap_exits(True)
  send(answers, start())
}

fn announce_and_call(call: fn() -> answer, calling: Subject(Nil)) -> answer {
  send(calling, Nil)
  call()
}
