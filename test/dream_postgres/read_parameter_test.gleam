//// `interceptor.read_parameter`: an interceptor reads the value of a
//// parameter with a codec, and a codec of another type is an error.

import dream_postgres/codec.{
  array, field, int, multirange, nullable, point, range, text, timestamp,
  timestamp_with_time_zone,
}
import dream_postgres/interceptor.{
  DifferentType, NamedPartNotReadable, SecretParameter, UnreadableText,
  deserialize_parameter,
}
import dream_postgres/query.{
  add_secret_parameter, get_statement_parameters, query,
}
import dream_postgres/range.{EmptyRange, Exclusive, Inclusive, Range, Unbounded}
import dream_test/matchers.{be_equal, be_error, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/address_codec.{type Address, Address, address_codec}
import fixtures/address_readers.{
  address_by_name_codec, address_by_position_codec,
  address_from_position_zero_codec, address_with_zip_codec,
  numbered_street_codec, place_codec, street_only_codec,
}
import fixtures/ltree_codec.{ltree_codec}
import fixtures/map_pin_codec.{Point, map_pin_codec}
import fixtures/mood_codec.{Angry, Happy, Sad, mood_codec}
import gleam/option.{None, Some}
import gleam/time/timestamp.{from_unix_seconds}
import matchers/extract_first.{extract_first}
import matchers/read_parameter_as.{read_parameter_as}

pub fn tests() -> TestSuite {
  describe("read_parameter", [
    it("an int parameter reads back as its number", fn() {
      // Act
      let actual_value = deserialize_parameter(field(int, 7), int)

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal(7)
      |> or_fail_with("Expected the int parameter to read as 7")
    }),
    it("an int parameter read as text is a different type", fn() {
      // Act
      let actual_value = deserialize_parameter(field(int, 7), text)

      // Assert
      actual_value
      |> should
      |> be_error()
      |> be_equal(DifferentType(field_codec: "int", read_codec: "text"))
      |> or_fail_with("Expected text to refuse the int parameter")
    }),
    it("a timestamptz parameter reads back with the timestamp codec", fn() {
      // Arrange
      let moment = from_unix_seconds(1_700_000_000)

      // Act
      let actual_value =
        deserialize_parameter(
          field(timestamp_with_time_zone, moment),
          timestamp,
        )

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal(moment)
      |> or_fail_with("Expected both codecs of Timestamp to read the value")
    }),
    it("a nullable int parameter reads back as its number", fn() {
      // Act
      let actual_value =
        deserialize_parameter(field(nullable(int), Some(7)), nullable(int))

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal(Some(7))
      |> or_fail_with("Expected the nullable int parameter to read as Some(7)")
    }),
    it("an app's own point is a different type for the point codec", fn() {
      // Arrange
      let pin = field(map_pin_codec(), Point(x: -122.68, y: 45.52))

      // Act
      let actual_value = deserialize_parameter(pin, point)

      // Assert
      actual_value
      |> should
      |> be_error()
      |> be_equal(DifferentType(field_codec: "geography", read_codec: "point"))
      |> or_fail_with("Expected point to refuse the app's own point")
    }),
    it("an app's own point reads back with the app's codec", fn() {
      // Arrange
      let pin = field(map_pin_codec(), Point(x: -122.5, y: 45.5))

      // Act
      let actual_value = deserialize_parameter(pin, map_pin_codec())

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal(Point(x: -122.5, y: 45.5))
      |> or_fail_with("Expected the pin to read back through its text")
    }),
    it("a mood parameter reads back as its enum value", fn() {
      // Act
      let actual_value =
        deserialize_parameter(field(mood_codec(), Sad), mood_codec())

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal(Sad)
      |> or_fail_with("Expected the mood parameter to read as Sad")
    }),
    it("an int parameter read as a mood is a different type", fn() {
      // Act
      let actual_value = deserialize_parameter(field(int, 7), mood_codec())

      // Assert
      actual_value
      |> should
      |> be_error()
      |> be_equal(DifferentType(field_codec: "int", read_codec: "enum mood"))
      |> or_fail_with("Expected the mood codec to refuse the int parameter")
    }),
    it("a parameter whose text does not parse cannot be read", fn() {
      // Act
      let actual_value =
        deserialize_parameter(field(ltree_codec(), "bad"), ltree_codec())

      // Assert
      actual_value
      |> should
      |> be_error()
      |> be_equal(UnreadableText(read_codec: "ltree", reason: "not an ltree"))
      |> or_fail_with("Expected the ltree text not to parse")
    }),
    it("a mood with no label in its codec cannot be read", fn() {
      // Act
      let actual_value =
        deserialize_parameter(field(mood_codec(), Angry), mood_codec())

      // Assert
      actual_value
      |> should
      |> be_error()
      |> be_equal(UnreadableText(
        read_codec: "enum mood",
        reason: "the value is not one of the labels of mood",
      ))
      |> or_fail_with("Expected the mood with no label not to be read")
    }),
    it("a secret parameter is never read", fn() {
      // Act
      let actual_value =
        query("SELECT $1")
        |> add_secret_parameter(int, 7)
        |> get_statement_parameters
        |> should
        |> extract_first

      // Assert
      actual_value
      |> read_parameter_as(int)
      |> be_error()
      |> be_equal(SecretParameter(codec_name: "int"))
      |> or_fail_with("Expected the secret parameter not to be read")
    }),
    it("a missing nullable mood reads back as None", fn() {
      // Act
      let actual_value =
        deserialize_parameter(
          field(nullable(mood_codec()), None),
          nullable(mood_codec()),
        )

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal(None)
      |> or_fail_with("Expected the missing mood to read as None")
    }),
    it("a present nullable mood reads back as its value", fn() {
      // Act
      let actual_value =
        deserialize_parameter(
          field(nullable(mood_codec()), Some(Happy)),
          nullable(mood_codec()),
        )

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal(Some(Happy))
      |> or_fail_with("Expected the nullable mood to read as Some(Happy)")
    }),
    it("an array of moods reads back as its values", fn() {
      // Act
      let actual_value =
        deserialize_parameter(
          field(array(mood_codec()), [Happy, Sad]),
          array(mood_codec()),
        )

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal([Happy, Sad])
      |> or_fail_with("Expected the moods to read back in order")
    }),
    it("a range of ltree paths reads back with its bounds", fn() {
      // Arrange
      let paths = Range(lower: Inclusive("a"), upper: Exclusive("m"))

      // Act
      let actual_value =
        deserialize_parameter(
          field(range(ltree_codec()), paths),
          range(ltree_codec()),
        )

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal(paths)
      |> or_fail_with("Expected the range to keep its bounds")
    }),
    it("an empty range of ltree paths reads back as empty", fn() {
      // Act
      let actual_value =
        deserialize_parameter(
          field(range(ltree_codec()), EmptyRange),
          range(ltree_codec()),
        )

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal(EmptyRange)
      |> or_fail_with("Expected the empty range to read as empty")
    }),
    it("a multirange of ltree paths reads back as its ranges", fn() {
      // Arrange
      let ranges = [Range(lower: Unbounded, upper: Inclusive("m"))]

      // Act
      let actual_value =
        deserialize_parameter(
          field(multirange(ltree_codec()), ranges),
          multirange(ltree_codec()),
        )

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal(ranges)
      |> or_fail_with("Expected the multirange to keep its ranges")
    }),
    it("a nullable mood read as a mood is a different type", fn() {
      // Act
      let actual_value =
        deserialize_parameter(
          field(nullable(mood_codec()), Some(Sad)),
          mood_codec(),
        )

      // Assert
      actual_value
      |> should
      |> be_error()
      |> be_equal(DifferentType(
        field_codec: "nullable enum mood",
        read_codec: "enum mood",
      ))
      |> or_fail_with("Expected the mood codec to refuse the nullable mood")
    }),
    it("an array of moods read as a nullable mood is a different type", fn() {
      // Act
      let actual_value =
        deserialize_parameter(
          field(array(mood_codec()), [Sad]),
          nullable(mood_codec()),
        )

      // Assert
      actual_value
      |> should
      |> be_error()
      |> be_equal(DifferentType(
        field_codec: "array of enum mood",
        read_codec: "nullable enum mood",
      ))
      |> or_fail_with("Expected the nullable codec to refuse the array")
    }),
    it("a nullable mood read as an array of moods is a different type", fn() {
      // Act
      let actual_value =
        deserialize_parameter(
          field(nullable(mood_codec()), None),
          array(mood_codec()),
        )

      // Assert
      actual_value
      |> should
      |> be_error()
      |> be_equal(DifferentType(
        field_codec: "nullable enum mood",
        read_codec: "array of enum mood",
      ))
      |> or_fail_with("Expected the array codec to refuse the nullable mood")
    }),
    it("an array of ltree paths read as a range is a different type", fn() {
      // Act
      let actual_value =
        deserialize_parameter(
          field(array(ltree_codec()), ["a"]),
          range(ltree_codec()),
        )

      // Assert
      actual_value
      |> should
      |> be_error()
      |> be_equal(DifferentType(
        field_codec: "array of ltree",
        read_codec: "range of ltree",
      ))
      |> or_fail_with("Expected the range codec to refuse the array")
    }),
    it("a range of ltree paths read as a multirange is a different type", fn() {
      // Act
      let actual_value =
        deserialize_parameter(
          field(range(ltree_codec()), EmptyRange),
          multirange(ltree_codec()),
        )

      // Assert
      actual_value
      |> should
      |> be_error()
      |> be_equal(DifferentType(
        field_codec: "range of ltree",
        read_codec: "multirange of ltree",
      ))
      |> or_fail_with("Expected the multirange codec to refuse the range")
    }),
    it("an address parameter reads back through its fields", fn() {
      // Act
      let actual_value =
        deserialize_parameter(
          field(address_codec(), main_street()),
          address_codec(),
        )

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal(main_street())
      |> or_fail_with("Expected the address to read back")
    }),
    it("an address parameter reads back by field position", fn() {
      // Act
      let actual_value =
        deserialize_parameter(
          field(address_codec(), main_street()),
          address_by_position_codec(),
        )

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal(main_street())
      |> or_fail_with("Expected the address to read back by position")
    }),
    it(
      "an address parameter read as another composite type is a different type",
      fn() {
        // Act
        let actual_value =
          deserialize_parameter(
            field(address_codec(), main_street()),
            place_codec(),
          )

        // Assert
        actual_value
        |> should
        |> be_error()
        |> be_equal(DifferentType(field_codec: "address", read_codec: "place"))
        |> or_fail_with("Expected place to refuse the address")
      },
    ),
    it("an address read with a field of another type is a different type", fn() {
      // Act
      let actual_value =
        deserialize_parameter(
          field(address_codec(), main_street()),
          numbered_street_codec(),
        )

      // Assert
      actual_value
      |> should
      |> be_error()
      |> be_equal(DifferentType(field_codec: "address", read_codec: "address"))
      |> or_fail_with("Expected an int street to refuse the text street")
    }),
    it("an address read with fewer fields is a different type", fn() {
      // Act
      let actual_value =
        deserialize_parameter(
          field(address_codec(), main_street()),
          street_only_codec(),
        )

      // Assert
      actual_value
      |> should
      |> be_error()
      |> be_equal(DifferentType(field_codec: "address", read_codec: "address"))
      |> or_fail_with("Expected a reader of one field to refuse two fields")
    }),
    it("an address read with more fields is a different type", fn() {
      // Act
      let actual_value =
        deserialize_parameter(
          field(address_codec(), main_street()),
          address_with_zip_codec(),
        )

      // Assert
      actual_value
      |> should
      |> be_error()
      |> be_equal(DifferentType(field_codec: "address", read_codec: "address"))
      |> or_fail_with("Expected a reader of three fields to refuse two fields")
    }),
    it("an address read from position 0 is a different type", fn() {
      // Act
      let actual_value =
        deserialize_parameter(
          field(address_codec(), main_street()),
          address_from_position_zero_codec(),
        )

      // Assert
      actual_value
      |> should
      |> be_error()
      |> be_equal(DifferentType(field_codec: "address", read_codec: "address"))
      |> or_fail_with("Expected position 0 to find no field")
    }),
    it("an address read by field name cannot be read", fn() {
      // Act
      let actual_value =
        deserialize_parameter(
          field(address_codec(), main_street()),
          address_by_name_codec(),
        )

      // Assert
      actual_value
      |> should
      |> be_error()
      |> be_equal(NamedPartNotReadable(read_codec: "address", name: "street"))
      |> or_fail_with("Expected a reader by name to be refused")
    }),
    it("an address parameter read as text is a different type", fn() {
      // Act
      let actual_value =
        deserialize_parameter(field(address_codec(), main_street()), text)

      // Assert
      actual_value
      |> should
      |> be_error()
      |> be_equal(DifferentType(field_codec: "address", read_codec: "text"))
      |> or_fail_with("Expected text to refuse the address")
    }),
  ])
}

fn main_street() -> Address {
  Address(street: "1 Main St", city: Some("Lyon"))
}
