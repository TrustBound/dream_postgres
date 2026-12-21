import dream_postgres/interceptor.{type Outcome, type Request, Request}
import gleam/io.{println}
import gleam/option.{unwrap}
import gleam/order.{Eq, Gt, Lt}
import gleam/time/duration.{compare, milliseconds}
import gleam/time/timestamp.{difference, system_time}

/// Puts a comment in front of the SQL, so that `pg_stat_activity` and the
/// server log show which app sent it.
pub fn tag_with_app_name(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  next(Request(..request, sql: "/* billing */ " <> request.sql))
}

/// Prints the name of each request that took more than 500 milliseconds,
/// or its SQL when it has no name.
pub fn log_slow_queries(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  let started = system_time()
  let outcome = next(request)
  let elapsed = difference(started, system_time())
  case compare(elapsed, milliseconds(500)) {
    Gt -> println("slow query: " <> unwrap(request.name, request.sql))
    Lt | Eq -> Nil
  }
  outcome
}
