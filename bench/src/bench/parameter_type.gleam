//// The parameter types that the workload can fill, and how the server's
//// type descriptions map to them.

import dream_postgres/internal/cell.{
  type TypeDescription, Array, Base, Composite, Domain, Enum, Multirange, Pseudo,
  Range,
}

/// A parameter type that the workload can fill with a value.
pub type ParameterType {
  BooleanType
  /// `int2`.
  SmallIntegerType
  /// `int4`.
  IntegerType
  /// `int8`.
  BigIntegerType
  /// `float4`.
  RealType
  /// `float8`.
  DoublePrecisionType
  NumericType
  /// `text`, `varchar`, `bpchar`, `name` and `citext`.
  TextType
  ByteaType
  UuidType
  JsonType
  JsonbType
  DateType
  /// `time`, with no time zone.
  TimeType
  /// `timestamp`, with no time zone.
  TimestampType
  /// `timestamptz`.
  TimestampWithTimeZoneType
  InetType
  /// An enum. An enum always has at least one label.
  EnumType(name: String, first_label: String, other_labels: List(String))
  ArrayType(element: ParameterType)
}

/// What a type description says about a parameter.
pub type Classification {
  /// A type that the workload can fill.
  ScalarParameter(parameter_type: ParameterType)
  /// An array: its element type is described next.
  ArrayParameter(element_type_id: Int)
  /// A type that the workload cannot fill, for example `vector`.
  UnsupportedParameter(type_name: String)
}

/// Classifies the description of a parameter type. A domain must be
/// described through its base types first (`catalog.describe_underlying`).
///
/// ## Parameters
///
/// - `description`: the description from the server's catalog
///
/// ## Returns
///
/// The parameter type, the element type of an array, or the name of a
/// type that the workload cannot fill.
pub fn classify(description: TypeDescription) -> Classification {
  case description.kind {
    Base -> classify_base(description.schema, description.name)
    Enum(labels:) -> classify_enum(description.name, labels)
    Array(element_type_id:) -> ArrayParameter(element_type_id)
    Composite(..) | Domain(..) | Range(..) | Multirange(..) | Pseudo ->
      UnsupportedParameter(description.schema <> "." <> description.name)
  }
}

fn classify_base(schema: String, name: String) -> Classification {
  case name {
    "bool" -> ScalarParameter(BooleanType)
    "int2" -> ScalarParameter(SmallIntegerType)
    "int4" -> ScalarParameter(IntegerType)
    "int8" -> ScalarParameter(BigIntegerType)
    "float4" -> ScalarParameter(RealType)
    "float8" -> ScalarParameter(DoublePrecisionType)
    "numeric" -> ScalarParameter(NumericType)
    "text" | "varchar" | "bpchar" | "name" | "citext" ->
      ScalarParameter(TextType)
    "bytea" -> ScalarParameter(ByteaType)
    "uuid" -> ScalarParameter(UuidType)
    "json" -> ScalarParameter(JsonType)
    "jsonb" -> ScalarParameter(JsonbType)
    "date" -> ScalarParameter(DateType)
    "time" -> ScalarParameter(TimeType)
    "timestamp" -> ScalarParameter(TimestampType)
    "timestamptz" -> ScalarParameter(TimestampWithTimeZoneType)
    "inet" -> ScalarParameter(InetType)
    _other -> UnsupportedParameter(schema <> "." <> name)
  }
}

fn classify_enum(name: String, labels: List(String)) -> Classification {
  case labels {
    [first_label, ..other_labels] ->
      ScalarParameter(EnumType(name:, first_label:, other_labels:))
    [] -> UnsupportedParameter(name <> " (an enum with no label)")
  }
}

/// The name of a parameter type in the workload file.
///
/// ## Parameters
///
/// - `parameter_type`: the type
///
/// ## Returns
///
/// The name, for example `uuid`. An enum is `enum` and an array is
/// `array`: their parts are fields of their own.
pub fn type_name(parameter_type: ParameterType) -> String {
  case parameter_type {
    BooleanType -> "bool"
    SmallIntegerType -> "int2"
    IntegerType -> "int4"
    BigIntegerType -> "int8"
    RealType -> "float4"
    DoublePrecisionType -> "float8"
    NumericType -> "numeric"
    TextType -> "text"
    ByteaType -> "bytea"
    UuidType -> "uuid"
    JsonType -> "json"
    JsonbType -> "jsonb"
    DateType -> "date"
    TimeType -> "time"
    TimestampType -> "timestamp"
    TimestampWithTimeZoneType -> "timestamptz"
    InetType -> "inet"
    EnumType(..) -> "enum"
    ArrayType(..) -> "array"
  }
}

/// The scalar parameter type of a name of `type_name`.
///
/// ## Parameters
///
/// - `name`: the name, for example `uuid`
///
/// ## Returns
///
/// - `Ok(ParameterType)`: the type
/// - `Error(Nil)`: the name is not a scalar type, for example `enum`
pub fn scalar_type_of_name(name: String) -> Result(ParameterType, Nil) {
  case name {
    "bool" -> Ok(BooleanType)
    "int2" -> Ok(SmallIntegerType)
    "int4" -> Ok(IntegerType)
    "int8" -> Ok(BigIntegerType)
    "float4" -> Ok(RealType)
    "float8" -> Ok(DoublePrecisionType)
    "numeric" -> Ok(NumericType)
    "text" -> Ok(TextType)
    "bytea" -> Ok(ByteaType)
    "uuid" -> Ok(UuidType)
    "json" -> Ok(JsonType)
    "jsonb" -> Ok(JsonbType)
    "date" -> Ok(DateType)
    "time" -> Ok(TimeType)
    "timestamp" -> Ok(TimestampType)
    "timestamptz" -> Ok(TimestampWithTimeZoneType)
    "inet" -> Ok(InetType)
    _other -> Error(Nil)
  }
}
