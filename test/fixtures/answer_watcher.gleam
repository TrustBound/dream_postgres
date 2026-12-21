//// A connection whose interceptor sends each outcome of the database to a
//// test.

import dream_postgres/interceptor.{type Outcome, type Request}
import dream_postgres/pool.{type Connection, add_connection_interceptor}
import gleam/erlang/process.{type Subject, send}

/// The connection with one more interceptor, which sends each outcome of
/// the rest of the chain to `seen`, and gives it unchanged.
///
/// ## Example
///
/// ```gleam
/// query("SELECT 1")
/// |> affected(watched(connection, sending_to: seen))
/// ```
pub fn watched(
  connection: Connection,
  sending_to seen: Subject(Outcome),
) -> Connection {
  add_connection_interceptor(connection, using: fn(request, next) {
    send_to(seen, request, next)
  })
}

fn send_to(
  seen: Subject(Outcome),
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  let outcome = next(request)
  send(seen, outcome)
  outcome
}
