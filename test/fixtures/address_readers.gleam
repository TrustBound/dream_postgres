//// Composite codecs whose readers read an address's fields in other ways,
//// and a composite of another type with the same fields, for the tests of
//// `read_parameter` on composite parameters.

import dream_postgres/codec.{type Codec, type Field, field, int, nullable, text}
import dream_postgres/row.{
  column, composite, get_column_at, get_column_named, row,
}
import fixtures/address_codec.{type Address, Address}
import gleam/option.{None}

/// An address codec whose reader reads each field by its position.
pub fn address_by_position_codec() -> Codec(Address) {
  composite(
    "address",
    read: {
      use street <- get_column_at(1, text)
      use city <- get_column_at(2, nullable(text))
      row(Address(street:, city:))
    },
    write: address_fields,
    placeholder: Address(street: "", city: None),
  )
}

/// An address codec whose reader reads each field by its name.
pub fn address_by_name_codec() -> Codec(Address) {
  composite(
    "address",
    read: {
      use street <- get_column_named("street", text)
      use city <- get_column_named("city", nullable(text))
      row(Address(street:, city:))
    },
    write: address_fields,
    placeholder: Address(street: "", city: None),
  )
}

/// An address codec whose reader starts at position 0, which no field has.
pub fn address_from_position_zero_codec() -> Codec(Address) {
  composite(
    "address",
    read: {
      use street <- get_column_at(0, text)
      row(Address(street:, city: None))
    },
    write: address_fields,
    placeholder: Address(street: "", city: None),
  )
}

/// An address codec whose reader reads only the street.
pub fn street_only_codec() -> Codec(String) {
  composite(
    "address",
    read: {
      use street <- column(text)
      row(street)
    },
    write: street_field,
    placeholder: "",
  )
}

/// An address codec whose reader reads a third field, which an address
/// does not have.
pub fn address_with_zip_codec() -> Codec(Address) {
  composite(
    "address",
    read: {
      use street <- column(text)
      use city <- column(nullable(text))
      use _zip <- column(text)
      row(Address(street:, city:))
    },
    write: address_fields,
    placeholder: Address(street: "", city: None),
  )
}

/// An address codec whose reader reads the street as an int.
pub fn numbered_street_codec() -> Codec(Int) {
  composite(
    "address",
    read: {
      use number <- column(int)
      row(number)
    },
    write: number_field,
    placeholder: 0,
  )
}

/// A codec of the composite type `place`, with the same fields as an
/// address.
pub fn place_codec() -> Codec(Address) {
  composite(
    "place",
    read: {
      use street <- column(text)
      use city <- column(nullable(text))
      row(Address(street:, city:))
    },
    write: address_fields,
    placeholder: Address(street: "", city: None),
  )
}

fn address_fields(address: Address) -> List(Field) {
  [field(text, address.street), field(nullable(text), address.city)]
}

fn street_field(street: String) -> List(Field) {
  [field(text, street)]
}

fn number_field(number: Int) -> List(Field) {
  [field(int, number)]
}
