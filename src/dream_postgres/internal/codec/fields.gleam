//// Convert the public field list of a composite or COPY row into values.

import dream_postgres/codec.{type Field, field_to_hidden}
import dream_postgres/internal/query/definition.{type Value}
import gleam/list.{map}

/// The fields of a value, as the hidden values that hidden code writes,
/// for the modules of this package.
pub fn serialize_hidden_fields(
  value: a,
  to_fields: fn(a) -> List(Field),
) -> List(Value) {
  value
  |> to_fields
  |> map(field_to_hidden)
}
