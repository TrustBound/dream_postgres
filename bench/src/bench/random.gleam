//// A seeded random number generator: SplitMix64. The same seed always
//// gives the same numbers, on any machine, so a workload or a fault
//// schedule made from a seed can be made again.

import gleam/int.{bitwise_and, bitwise_exclusive_or, bitwise_shift_right}

const sixty_four_bits = 0xFFFFFFFFFFFFFFFF

const golden_gamma = 0x9E3779B97F4A7C15

const first_multiplier = 0xBF58476D1CE4E5B9

const second_multiplier = 0x94D049BB133111EB

/// The state of the generator. Each draw gives a number and the next
/// state.
pub opaque type Random {
  Random(state: Int)
}

/// A generator that starts from a seed.
///
/// ## Parameters
///
/// - `seed`: any integer. Only its low 64 bits count.
///
/// ## Returns
///
/// The generator.
pub fn new(seed: Int) -> Random {
  Random(bitwise_and(seed, sixty_four_bits))
}

/// The next number, from 0 to 2^64 - 1.
///
/// ## Parameters
///
/// - `random`: the generator
///
/// ## Returns
///
/// The number and the next state of the generator.
pub fn next(random: Random) -> #(Int, Random) {
  let state = bitwise_and(random.state + golden_gamma, sixty_four_bits)
  let mixed =
    bitwise_and(
      bitwise_exclusive_or(state, bitwise_shift_right(state, 30))
        * first_multiplier,
      sixty_four_bits,
    )
  let mixed =
    bitwise_and(
      bitwise_exclusive_or(mixed, bitwise_shift_right(mixed, 27))
        * second_multiplier,
      sixty_four_bits,
    )
  let number = bitwise_exclusive_or(mixed, bitwise_shift_right(mixed, 31))
  #(number, Random(state))
}

/// The next number from 0 to `limit - 1`.
///
/// ## Parameters
///
/// - `random`: the generator
/// - `limit`: the count of possible numbers. A limit below 1 gives 0.
///
/// ## Returns
///
/// The number and the next state of the generator.
pub fn integer_below(random: Random, limit: Int) -> #(Int, Random) {
  let #(number, next_random) = next(random)
  case limit < 1 {
    True -> #(0, next_random)
    False -> #(number % limit, next_random)
  }
}

/// The next `count` bytes.
///
/// ## Parameters
///
/// - `random`: the generator
/// - `count`: the number of bytes
///
/// ## Returns
///
/// The bytes, as a list of integers from 0 to 255, and the next state of
/// the generator.
pub fn bytes(random: Random, count: Int) -> #(List(Int), Random) {
  collect_bytes(random, count, [])
}

fn collect_bytes(
  random: Random,
  count: Int,
  collected: List(Int),
) -> #(List(Int), Random) {
  case count < 1 {
    True -> #(collected, random)
    False -> {
      let #(byte, next_random) = integer_below(random, 256)
      collect_bytes(next_random, count - 1, [byte, ..collected])
    }
  }
}
