//// Generated values for the parameters, the pgbench way: each value comes
//// from the seeded generator, so the same seed gives the same workload.

import bench/parameter_type.{
  type ParameterType, ArrayType, BigIntegerType, BooleanType, ByteaType,
  DateType, DoublePrecisionType, EnumType, InetType, IntegerType, JsonType,
  JsonbType, NumericType, RealType, SmallIntegerType, TextType, TimeType,
  TimestampType, TimestampWithTimeZoneType, UuidType,
}
import bench/random.{type Random, bytes, integer_below}
import bench/workload.{
  type WorkloadValue, ArrayValue, BooleanValue, BytesValue, DateValue,
  FloatValue, IntegerValue, TextValue, TimeValue, TimestampValue,
}
import gleam/bit_array.{base16_encode}
import gleam/int.{bitwise_and, bitwise_or, to_float, to_string}
import gleam/list.{drop, first, fold, index_map, length, map, reverse}
import gleam/result.{unwrap}
import gleam/string.{join, lowercase}

/// 2025-01-01, in days since 1970-01-01.
const first_generated_day = 20_089

/// 2025-01-01T00:00:00Z, in microseconds since 1970-01-01.
const first_generated_microsecond = 1_735_689_600_000_000

const days_in_two_years = 730

const microseconds_in_two_years = 63_072_000_000_000

const microseconds_in_a_day = 86_400_000_000

/// The longest array that the generator makes.
const longest_array = 3

/// A value of a type, from the generator.
///
/// | Type | Value |
/// |---|---|
/// | `bool` | true or false |
/// | `int2`, `int4`, `int8` | 1 to 32,766, 1,000,000 or 1,000,000,000 |
/// | `float4`, `float8`, `numeric` | 0.00 to 999.99 |
/// | `text` | `bench-` and 12 hexadecimal digits |
/// | `bytea` | 16 bytes |
/// | `uuid` | a version 4 UUID |
/// | `json`, `jsonb` | `{"bench":` and a number `}` |
/// | `date`, `timestamp`, `timestamptz` | a moment of 2025 or 2026 |
/// | `time` | a moment of the day |
/// | `inet` | an address of 10.0.0.0/8 |
/// | an enum | one of its labels |
/// | an array | 0 to 3 elements of its element type |
///
/// ## Parameters
///
/// - `parameter_type`: the type
/// - `random`: the generator
///
/// ## Returns
///
/// The value and the next state of the generator.
pub fn generate_value(
  parameter_type: ParameterType,
  random: Random,
) -> #(WorkloadValue, Random) {
  case parameter_type {
    BooleanType -> {
      let #(number, random) = integer_below(random, 2)
      #(BooleanValue(number == 1), random)
    }
    SmallIntegerType -> positive_integer(random, 32_766)
    IntegerType -> positive_integer(random, 1_000_000)
    BigIntegerType -> positive_integer(random, 1_000_000_000)
    RealType | DoublePrecisionType | NumericType -> {
      let #(hundredths, random) = integer_below(random, 100_000)
      #(FloatValue(to_float(hundredths) /. 100.0), random)
    }
    TextType -> {
      let #(text_bytes, random) = bytes(random, 6)
      #(TextValue("bench-" <> lowercase(hexadecimal(text_bytes))), random)
    }
    ByteaType -> {
      let #(value_bytes, random) = bytes(random, 16)
      #(BytesValue(to_bit_array(value_bytes)), random)
    }
    UuidType -> {
      let #(uuid_bytes, random) = bytes(random, 16)
      #(BytesValue(to_bit_array(version_four(uuid_bytes))), random)
    }
    JsonType | JsonbType -> {
      let #(number, random) = integer_below(random, 1_000_000)
      #(TextValue("{\"bench\":" <> to_string(number) <> "}"), random)
    }
    DateType -> {
      let #(day, random) = integer_below(random, days_in_two_years)
      #(DateValue(first_generated_day + day), random)
    }
    TimeType -> {
      let #(microsecond, random) = integer_below(random, microseconds_in_a_day)
      #(TimeValue(microsecond), random)
    }
    TimestampType | TimestampWithTimeZoneType -> {
      let #(microsecond, random) =
        integer_below(random, microseconds_in_two_years)
      #(TimestampValue(first_generated_microsecond + microsecond), random)
    }
    InetType -> {
      let #(octets, random) = bytes(random, 3)
      #(TextValue("10." <> dotted(octets)), random)
    }
    EnumType(first_label:, other_labels:, ..) -> {
      let labels = [first_label, ..other_labels]
      let #(index, random) = integer_below(random, length(labels))
      let label = labels |> drop(index) |> first |> unwrap(first_label)
      #(TextValue(label), random)
    }
    ArrayType(element:) -> {
      let #(length, random) = integer_below(random, longest_array + 1)
      generate_elements(element, length, random, [])
    }
  }
}

fn positive_integer(random: Random, limit: Int) -> #(WorkloadValue, Random) {
  let #(number, random) = integer_below(random, limit)
  #(IntegerValue(number + 1), random)
}

fn generate_elements(
  element: ParameterType,
  length: Int,
  random: Random,
  generated: List(WorkloadValue),
) -> #(WorkloadValue, Random) {
  case length < 1 {
    True -> #(ArrayValue(reverse(generated)), random)
    False -> {
      let #(value, random) = generate_value(element, random)
      generate_elements(element, length - 1, random, [value, ..generated])
    }
  }
}

fn to_bit_array(byte_values: List(Int)) -> BitArray {
  fold(byte_values, <<>>, fn(collected, byte) { <<collected:bits, byte:8>> })
}

fn hexadecimal(byte_values: List(Int)) -> String {
  base16_encode(to_bit_array(byte_values))
}

fn dotted(octets: List(Int)) -> String {
  octets |> map(to_string) |> join(".")
}

/// Sets the version bits (0100) of byte 6 and the variant bits (10) of
/// byte 8, as RFC 9562 says for a random UUID.
fn version_four(byte_values: List(Int)) -> List(Int) {
  index_map(byte_values, fn(byte, index) {
    case index {
      6 -> bitwise_or(bitwise_and(byte, 0x0F), 0x40)
      8 -> bitwise_or(bitwise_and(byte, 0x3F), 0x80)
      _other -> byte
    }
  })
}
