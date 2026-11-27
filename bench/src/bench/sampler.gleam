//// A process that takes a sample at a fixed interval until it is
//// stopped, and the BEAM sample of the runners: memory, processes and
//// ports.

import gleam/erlang/process.{type Subject, new_subject, receive, send, spawn}
import gleam/int.{max}
import gleam/list.{reverse}

/// The state of the BEAM at one moment.
pub type BeamSample {
  BeamSample(
    /// The seconds since the sampler started.
    seconds: Int,
    /// `erlang:memory(total)`.
    memory_bytes: Int,
    processes: Int,
    ports: Int,
  )
}

/// A running sampler.
pub opaque type Sampler(sample) {
  Sampler(control: Subject(SamplerMessage(sample)))
}

type SamplerMessage(sample) {
  StopSampling(reply: Subject(List(sample)))
}

/// Why a sampler gave no samples.
pub type SamplerError {
  /// The sampler process did not start in time.
  SamplerDidNotStart
  /// The sampler process did not answer the stop in time.
  SamplerDidNotAnswer
}

@external(erlang, "bench_ffi", "monotonic_nanoseconds")
fn monotonic_nanoseconds() -> Int

@external(erlang, "bench_ffi", "beam_memory_bytes")
fn beam_memory_bytes() -> Int

@external(erlang, "bench_ffi", "process_count")
fn process_count() -> Int

@external(erlang, "bench_ffi", "port_count")
fn port_count() -> Int

/// The BEAM's memory, process count and port count now.
///
/// ## Parameters
///
/// - `seconds`: the seconds since the sampler started
///
/// ## Returns
///
/// The sample.
pub fn beam_sample(seconds: Int) -> BeamSample {
  BeamSample(
    seconds:,
    memory_bytes: beam_memory_bytes(),
    processes: process_count(),
    ports: port_count(),
  )
}

/// Starts a sampler in a new process, linked to the caller. Its first
/// sample comes one interval after the start.
///
/// ## Parameters
///
/// - `interval_milliseconds`: the time between two samples
/// - `measure`: takes one sample, from the seconds since the start
///
/// ## Returns
///
/// - `Ok(Sampler)`: the running sampler
/// - `Error(SamplerDidNotStart)`: the process did not start in 5 seconds
pub fn start_sampler(
  interval_milliseconds: Int,
  measure: fn(Int) -> sample,
) -> Result(Sampler(sample), SamplerError) {
  let ready = new_subject()
  spawn(fn() {
    let control = new_subject()
    send(ready, control)
    let started = monotonic_nanoseconds()
    sample_loop(control, started, 1, interval_milliseconds, measure, [])
  })
  case receive(ready, 5000) {
    Ok(control) -> Ok(Sampler(control))
    Error(Nil) -> Error(SamplerDidNotStart)
  }
}

fn sample_loop(
  control: Subject(SamplerMessage(sample)),
  started: Int,
  tick: Int,
  interval_milliseconds: Int,
  measure: fn(Int) -> sample,
  samples: List(sample),
) -> Nil {
  let due = started + tick * interval_milliseconds * 1_000_000
  let wait = max(0, { due - monotonic_nanoseconds() } / 1_000_000)
  case receive(control, wait) {
    Ok(StopSampling(reply:)) -> send(reply, reverse(samples))
    Error(Nil) -> {
      let seconds = tick * interval_milliseconds / 1000
      let sample = measure(seconds)
      sample_loop(control, started, tick + 1, interval_milliseconds, measure, [
        sample,
        ..samples
      ])
    }
  }
}

/// Stops a sampler and gives its samples.
///
/// ## Parameters
///
/// - `sampler`: the sampler
///
/// ## Returns
///
/// - `Ok(samples)`: the samples, in the order they were taken
/// - `Error(SamplerDidNotAnswer)`: the sampler did not answer in 30
///   seconds, for example because a sample was stuck
pub fn stop_sampler(
  sampler: Sampler(sample),
) -> Result(List(sample), SamplerError) {
  let reply = new_subject()
  send(sampler.control, StopSampling(reply))
  case receive(reply, 30_000) {
    Ok(samples) -> Ok(samples)
    Error(Nil) -> Error(SamplerDidNotAnswer)
  }
}
