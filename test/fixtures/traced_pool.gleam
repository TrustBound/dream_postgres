//// A remote endpoint for the app and another for a listener. Only
//// operations on those two test-owned loopback ports can reach this check.

import dream_postgres/codec.{int}
import dream_postgres/config.{
  Free, set_health_check_interval, set_pool_events, set_pool_size,
}
import dream_postgres/listener.{listen, start_listener, stop_listener}
import dream_postgres/pool.{start_pool, stop_pool}
import dream_postgres/query.{one, query}
import dream_postgres/row.{single}
import driver/proxy.{start_proxy, stop_proxy}
import driver/servers.{first_driver_server}
import driver/test_tracer.{
  type RecordedSpan, record_every_process_here, spans_now, spans_on_ports,
  stop_recording_every_process,
}
import fixtures/server_pools.{config}
import gleam/erlang/process.{new_subject, receive}
import gleam/int.{to_string}
import gleam/result.{map_error, try}
import gleam/string.{inspect}

/// Caller spans recorded on the two dedicated ports.
pub type Observed {
  /// The port of the main pool and every span from both connections.
  Observed(port: String, spans: List(RecordedSpan))
}

/// Wait for three idle announcements so periodic health checks must run.
/// Then run a SELECT which also requires a real built-in type lookup.
pub fn read_pool_spans() {
  record_every_process_here()
  let result = with_proxy(watch_listener)
  stop_recording_every_process()
  result
}

fn with_proxy(run) {
  use #(port, proxy) <- try(start_proxy(first_driver_server.port))
  let result = run(port)
  stop_proxy(proxy)
  result
}

fn watch_listener(port) {
  use listener <- try(start_listener(config(port)) |> map_error(inspect))
  let result = subscribe(listener, port)
  stop_listener(listener)
  result
}

fn subscribe(listener, port) {
  use _subscription <- try(
    listen(listener, "trace_events", new_subject()) |> map_error(inspect),
  )
  with_proxy(read_spans(port, _))
}

fn read_spans(listener_port, port) {
  let events = new_subject()
  let settings =
    config(port)
    |> set_pool_size(1)
    |> set_health_check_interval(20)
    |> set_pool_events(events)
  use pool <- try(start_pool(settings) |> map_error(inspect))
  let result = run_query(pool, events)
  stop_pool(pool)
  use _value <- try(result)
  let ports = [to_string(port), to_string(listener_port)]
  Ok(Observed(to_string(port), spans_on_ports(spans_now(), ports)))
}

fn run_query(pool, events) {
  use Nil <- try(wait_for_events(events, 3))
  one(query("SELECT 1"), single(int), pool) |> map_error(inspect)
}

fn wait_for_events(events, remaining) {
  case receive(events, 5000), remaining {
    Ok(Free(_)), 1 -> Ok(Nil)
    Ok(Free(_)), n -> wait_for_events(events, n - 1)
    Ok(_other), n -> wait_for_events(events, n)
    Error(Nil), _ -> Error("No further health checks on the public pool")
  }
}
