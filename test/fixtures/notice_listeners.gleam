//// Change the registration while the original receiver is still alive.
//// The server provides evidence of the last subscription being removed.

import dream_postgres/codec.{bool, text}
import dream_postgres/listener.{
  NotificationArrived, listen, start_listener, stop_listener,
}
import dream_postgres/query.{one, parameter, query, run_sql}
import dream_postgres/row.{single}
import driver/servers.{first_driver_server}
import fixtures/listen_messages.{wait_for_down}
import fixtures/live_query.{run_session}
import fixtures/now_milliseconds.{now_milliseconds}
import fixtures/server_pools.{config}
import gleam/erlang/process.{
  monitor, named_subject, new_name, new_subject, receive, register, self, send,
  sleep, spawn_unlinked, unregister,
}
import gleam/int.{to_string}
import gleam/io.{println_error}
import gleam/result.{map_error, replace_error, try}
import gleam/string.{inspect}

/// Verification by receipt, subscription order and PostgreSQL's last command.
pub type Report {
  /// The subscription with the vanished name cannot revive later.
  Report(first: String, second: String, later: String, retried: Bool)
}

/// Leave another subscription in place, then subscribe again after the loss.
pub fn read_remaining() {
  with_listener(check_other)
}

/// The only recipient unregisters its name without exiting.
pub fn read_after_unregister() {
  with_listener(last_unregistered)
}

/// The owner of the only recipient exits.
pub fn read_after_exit() {
  with_listener(last_exited)
}

fn with_listener(run) {
  let port = first_driver_server.port
  let channel = "dream_delivery_" <> to_string(unique_number())
  use listener <- try(start_listener(config(port)) |> map_error(inspect))
  let answer = run_session(port, run(listener, channel, _))
  stop_listener(listener)
  answer
}

fn check_other(listener, channel, held) {
  let name = new_name("listener_lost")
  use Nil <- try(lose_name(listener, channel, name))
  let other = new_subject()
  use _listener <- try(listen(listener, channel, other) |> map_error(inspect))
  use Nil <- try(notify(channel, "first", held))
  use first <- try(payload(other, channel))
  let later = new_subject()
  use _new <- try(listen(listener, channel, later) |> map_error(inspect))
  use Nil <- try(
    register(self(), name) |> replace_error("No second registration"),
  )
  let result = notify(channel, "second", held)
  let second = payload(other, channel)
  let new_message = payload(later, channel)
  let old = receive(named_subject(name), 0)
  use Nil <- try(
    unregister(name) |> replace_error("Cannot clear the second registration"),
  )
  use Nil <- try(result)
  use second <- try(second)
  use later <- try(new_message)
  Ok(Report(first, second, later, result.is_ok(old)))
}

fn lose_name(listener, channel, name) {
  use Nil <- try(
    register(self(), name)
    |> replace_error("Cannot register the notification receiver"),
  )
  let subscription = listen(listener, channel, named_subject(name))
  use Nil <- try(
    unregister(name) |> replace_error("Cannot clear the notification receiver"),
  )
  use _subscribed <- try(subscription |> map_error(inspect))
  Ok(Nil)
}

fn last_unregistered(listener, channel, held) {
  use Nil <- try(lose_name(listener, channel, new_name("last_listener")))
  use Nil <- try(notify(channel, "last", held))
  wait_for_unlisten(channel, held, now_milliseconds() + 5000)
}

fn last_exited(listener, channel, held) {
  let ready = new_subject()
  let pid = spawn_unlinked(fn() { own_subject(ready) })
  let watch = monitor(pid)
  use #(messages, stop) <- try(
    receive(ready, 2000) |> replace_error("Subscriber did not start"),
  )
  let result = listen(listener, channel, messages)
  send(stop, Nil)
  use Nil <- try(wait_for_down(watch, within: 2000))
  use _subscribed <- try(result |> map_error(inspect))
  wait_for_unlisten(channel, held, now_milliseconds() + 5000)
}

fn own_subject(ready) {
  let stop = new_subject()
  send(ready, #(new_subject(), stop))
  case receive(stop, 10_000) {
    Ok(Nil) -> Nil
    Error(Nil) ->
      println_error("Subscriber owner did not receive its stop signal")
  }
}

fn notify(channel, value, held) {
  run_sql("NOTIFY " <> channel <> ", '" <> value <> "'", held)
  |> map_error(inspect)
}

fn payload(messages, channel) {
  case receive(messages, 2000) {
    Ok(NotificationArrived(found, body, _)) if found == channel -> Ok(body)
    other ->
      Error("Expected notification on " <> channel <> ": " <> inspect(other))
  }
}

fn wait_for_unlisten(channel, held, deadline) {
  let expected = "UNLISTEN \"" <> channel <> "\""
  let sql =
    "SELECT EXISTS (SELECT FROM pg_stat_activity WHERE datname = current_database() AND query = $1 AND state = 'idle')"
  use seen <- try(
    query(sql)
    |> parameter(text, expected)
    |> one(single(bool), held)
    |> map_error(inspect),
  )
  case seen {
    True -> Ok(Nil)
    False -> retry_unlisten(channel, held, deadline, expected)
  }
}

fn retry_unlisten(channel, held, deadline, expected) {
  case now_milliseconds() >= deadline {
    True -> Error("Server did not observe " <> expected)
    False -> {
      sleep(10)
      wait_for_unlisten(channel, held, deadline)
    }
  }
}

@external(erlang, "driver_connection_test_ffi", "unique_lock_key")
fn unique_number() -> Int
