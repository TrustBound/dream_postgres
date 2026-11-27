//// A small fixture file of recorded queries, as the proxy's recorder
//// writes them, and the statement shapes that a Describe would give for
//// it.

import bench/parameter_type.{TextType, UuidType}
import bench/workload_maker.{type StatementShape, Described}
import gleam/dict.{type Dict, from_list}

/// The reset that the fixture file starts with.
pub const truncate_sql = "TRUNCATE TABLE users"

/// An insert that returns the new row's id.
pub const insert_returning_sql =
  "INSERT INTO users (email) VALUES ($1) RETURNING id"

/// A select by that id.
pub const select_by_id_sql =
  "SELECT id, active, score, rank, note FROM users WHERE id = $1"

/// An insert that the recording saw fail.
pub const failing_insert_sql = "INSERT INTO users (email) VALUES ($1)"

/// A statement that the Describe step never saw.
pub const undescribed_sql = "SELECT 1 FROM missing"

/// The text of the fixture file: a reset, an insert that returns an id, a
/// select by that id, a failed insert, and a statement with no shape.
pub fn recorded_file_text() -> String {
  "{\"queries\":[
  {\"hash\":\"a1\",\"request\":{\"sql\":\"" <> truncate_sql <> "\"},
   \"response\":{\"type\":\"success\",\"count\":0,\"rows\":[]}},
  {\"hash\":\"b2\",\"request\":{\"sql\":\"" <> insert_returning_sql <> "\"},
   \"response\":{\"type\":\"success\",\"count\":1,\"rows\":[
     {\"type\":\"Array\",\"value\":[{\"type\":\"BitArray\",\"value\":\"0F4F2C4E6A1B4C2D9E3FA1B2C3D4E5F6\"}]}]}},
  {\"hash\":\"c3\",\"request\":{\"sql\":\"" <> select_by_id_sql <> "\"},
   \"response\":{\"type\":\"success\",\"count\":1,\"rows\":[
     {\"type\":\"Array\",\"value\":[
       {\"type\":\"BitArray\",\"value\":\"0F4F2C4E6A1B4C2D9E3FA1B2C3D4E5F6\"},
       {\"type\":\"Bool\",\"value\":true},
       {\"type\":\"Float\",\"value\":11.5},
       {\"type\":\"Int\",\"value\":3},
       {\"type\":\"Nil\",\"value\":null}]}]}},
  {\"hash\":\"d4\",\"request\":{\"sql\":\"" <> failing_insert_sql <> "\"},
   \"response\":{\"type\":\"error\",\"error_code\":\"QUERY_ERROR\",
     \"error_name\":\"query_error\",\"error_message\":\"duplicate key\"}},
  {\"hash\":\"e5\",\"request\":{\"sql\":\"" <> undescribed_sql <> "\"},
   \"response\":{\"type\":\"success\",\"count\":0,\"rows\":[]}}
]}"
}

/// A fixture file with a value type that the recorder never writes.
pub fn unknown_value_type_text() -> String {
  "{\"queries\":[{\"hash\":\"f6\",\"request\":{\"sql\":\"SELECT 1\"},
   \"response\":{\"type\":\"success\",\"count\":1,\"rows\":[
     {\"type\":\"Array\",\"value\":[{\"type\":\"Decimal\",\"value\":\"1.0\"}]}]}}]}"
}

/// The 16 bytes of the id that the insert returned.
pub fn inserted_id() -> BitArray {
  <<
    0x0F,
    0x4F,
    0x2C,
    0x4E,
    0x6A,
    0x1B,
    0x4C,
    0x2D,
    0x9E,
    0x3F,
    0xA1,
    0xB2,
    0xC3,
    0xD4,
    0xE5,
    0xF6,
  >>
}

/// The shapes of the statements, as the Describe step gives them. The
/// statement with no shape is left out.
pub fn statement_shapes() -> Dict(String, StatementShape) {
  from_list([
    #(insert_returning_sql, Described([TextType])),
    #(select_by_id_sql, Described([UuidType])),
    #(failing_insert_sql, Described([TextType])),
  ])
}
