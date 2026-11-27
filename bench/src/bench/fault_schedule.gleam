//// The seeded fault schedule of the soak. The seed sets the moment of
//// each fault inside its period, the backend that each terminate picks,
//// and which queries sleep past their deadline, so a soak can be run
//// again with the same faults.

import bench/random.{type Random, integer_below, new}
import gleam/int.{compare}
import gleam/list.{flatten, reverse, sort}

/// The longest delay of a fault after the start of its period.
pub const largest_jitter_seconds = 30

/// One fault.
pub type Fault {
  /// `docker restart` of the bench container.
  RestartContainer
  /// `docker network disconnect` of the bench container, then
  /// `docker network connect` after the given seconds.
  DisconnectNetwork(reconnect_after_seconds: Int)
  /// `pg_terminate_backend` on one backend of the soak's pool. The choice
  /// picks the backend: its position in the backends, ordered by process
  /// ID, is the choice modulo their count.
  TerminateBackend(choice: Int)
}

/// A fault at its moment, in seconds from the start of the soak.
pub type ScheduledFault {
  ScheduledFault(at_seconds: Int, fault: Fault)
}

/// The faults of a soak, in time order: a restart every 10 minutes, a
/// network disconnect of 20 seconds every 7 minutes, and a terminate
/// every 2 minutes. Each fault comes up to 30 seconds after the start of
/// its period. No fault comes at second 0 or after the end.
///
/// ## Parameters
///
/// - `seed`: the seed
/// - `duration_seconds`: the length of the soak
///
/// ## Returns
///
/// The faults, ordered by their moment.
pub fn fault_schedule(
  seed: Int,
  duration_seconds: Int,
) -> List(ScheduledFault) {
  let random = new(seed)
  let #(restarts, random) =
    periodic(random, 600, duration_seconds, fn(random) {
      #(RestartContainer, random)
    })
  let #(disconnects, random) =
    periodic(random, 420, duration_seconds, fn(random) {
      #(DisconnectNetwork(20), random)
    })
  let #(terminates, _random) =
    periodic(random, 120, duration_seconds, fn(random) {
      let #(choice, random) = integer_below(random, 1_000_000)
      #(TerminateBackend(choice), random)
    })
  [restarts, disconnects, terminates]
  |> flatten
  |> sort(fn(first, second) { compare(first.at_seconds, second.at_seconds) })
}

fn periodic(
  random: Random,
  period_seconds: Int,
  duration_seconds: Int,
  make: fn(Random) -> #(Fault, Random),
) -> #(List(ScheduledFault), Random) {
  periodic_loop(
    random,
    period_seconds,
    period_seconds,
    duration_seconds,
    make,
    [],
  )
}

fn periodic_loop(
  random: Random,
  period_start: Int,
  period_seconds: Int,
  duration_seconds: Int,
  make: fn(Random) -> #(Fault, Random),
  scheduled: List(ScheduledFault),
) -> #(List(ScheduledFault), Random) {
  case period_start >= duration_seconds {
    True -> #(reverse(scheduled), random)
    False -> {
      let #(jitter, random) = integer_below(random, largest_jitter_seconds)
      let #(fault, random) = make(random)
      periodic_loop(
        random,
        period_start + period_seconds,
        period_seconds,
        duration_seconds,
        make,
        [ScheduledFault(period_start + jitter, fault), ..scheduled],
      )
    }
  }
}

/// Whether a query of the soak sleeps past its deadline: 1 query in
/// 1,000, picked by the seed.
///
/// ## Parameters
///
/// - `seed`: the seed of the soak
/// - `sequence`: the sequence number of the query
///
/// ## Returns
///
/// `True` for the queries that sleep.
pub fn sleeps_past_deadline(seed: Int, sequence: Int) -> Bool {
  let #(draw, _random) = new(seed * 1_000_003 + sequence) |> integer_below(1000)
  draw == 0
}
