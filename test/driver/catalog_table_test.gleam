//// Check descriptions and failures received through a public statement.
//// The proxy only supplies PostgreSQL wire responses.

import dream_postgres/codec.{int, range}
import dream_postgres/error.{
  CircularDomain, MissingPart, UnknownType, UnknownTypeKind, UnreadableCatalog,
  UnreadableRow,
}
import dream_postgres/raw.{
  type Cell, type TypeDescription, type TypeKind, Array, Base, Binary, Composite,
  Domain, Enum, Multirange, Null, Pseudo, Range, Text, TypeDescription,
}
import dream_test/matchers.{be_equal, be_ok, be_some, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/catalog_peer.{read_types, read_with_codec, rejected_lookup}
import fixtures/query_peer.{catalog_rows}
import gleam/bit_array.{from_string}
import gleam/int.{to_string}
import matchers/extract_catalog_type.{extract_catalog_type}

/// The tests of the table of type descriptions.
pub fn tests() -> TestSuite {
  describe("dream_postgres/internal/driver/catalog_table", [
    group("kinds", kind_tests()),
    group("lookups", lookup_tests()),
    group("errors", error_tests()),
  ])
}

// Rows ------------------------------------------------------------------------

fn text(value: String) -> Cell {
  Text(from_string(value))
}

fn number(value: Int) -> Cell {
  text(to_string(value))
}

/// A type row with no element, base, subtype or range.
fn type_row(
  id: Int,
  name: String,
  kind: String,
  category: String,
) -> List(Cell) {
  type_row_with(id, name, kind, category, #(0, 0, 0, 0))
}

/// A type row with its element, base, subtype and range OIDs.
fn type_row_with(
  id: Int,
  name: String,
  kind: String,
  category: String,
  parts: #(Int, Int, Int, Int),
) -> List(Cell) {
  [
    text("type"),
    number(id),
    Null,
    text("pg_catalog"),
    text(name),
    text(kind),
    text(category),
    number(parts.0),
    number(parts.1),
    number(parts.2),
    number(parts.3),
  ]
}

fn label_row(type_id: Int, position: String, label: String) -> List(Cell) {
  [
    text("label"),
    number(type_id),
    text(position),
    text(label),
    Null,
    Null,
    Null,
    Null,
    Null,
    Null,
    Null,
  ]
}

fn field_row(
  type_id: Int,
  position: String,
  name: String,
  field_type_id: Int,
) -> List(Cell) {
  [
    text("field"),
    number(type_id),
    text(position),
    text(name),
    number(field_type_id),
    Null,
    Null,
    Null,
    Null,
    Null,
    Null,
  ]
}

fn int4_row() -> List(Cell) {
  type_row(23, "int4", "b", "N")
}

/// The description of a type of the schema `pg_catalog`.
fn pg_catalog_type(id: Int, name: String, kind: TypeKind) -> TypeDescription {
  TypeDescription(id:, schema: "pg_catalog", name:, kind:)
}

// Kinds -----------------------------------------------------------------------

fn kind_tests() {
  [
    it("reads a base type", fn() {
      // Arrange
      let rows = [int4_row()]

      // Act
      let table = read_types(23, rows)

      // Assert
      table
      |> should
      |> be_ok
      |> extract_catalog_type(type_id: 23)
      |> be_some
      |> be_equal(pg_catalog_type(23, "int4", Base))
      |> or_fail_with("Expected int4 as a base type")
    }),
    it("reads an array as the array of its element", fn() {
      // Arrange
      let rows = [
        int4_row(),
        type_row_with(1007, "_int4", "b", "A", #(23, 0, 0, 0)),
      ]

      // Act
      let table = read_types(1007, rows)

      // Assert
      table
      |> should
      |> be_ok
      |> extract_catalog_type(type_id: 1007)
      |> be_some
      |> be_equal(pg_catalog_type(1007, "_int4", Array(23)))
      |> or_fail_with("Expected _int4 as an array of int4")
    }),
    it(
      "reads a base type with an element outside the category A as a base type",
      fn() {
        // Arrange
        let rows = [
          type_row(701, "float8", "b", "N"),
          type_row_with(600, "point", "b", "G", #(701, 0, 0, 0)),
        ]

        // Act
        let table = read_types(600, rows)

        // Assert
        table
        |> should
        |> be_ok
        |> extract_catalog_type(type_id: 600)
        |> be_some
        |> be_equal(pg_catalog_type(600, "point", Base))
        |> or_fail_with("Expected point as a base type")
      },
    ),
    it("reads a composite with its fields in order", fn() {
      // Arrange
      let rows = [
        type_row(16, "bool", "b", "B"),
        int4_row(),
        type_row(900, "pair", "c", "C"),
        field_row(900, "1", "a", 23),
        field_row(900, "3", "c", 16),
      ]

      // Act
      let table = read_types(900, rows)

      // Assert
      table
      |> should
      |> be_ok
      |> extract_catalog_type(type_id: 900)
      |> be_some
      |> be_equal(pg_catalog_type(
        900,
        "pair",
        Composite([#("a", 23), #("c", 16)]),
      ))
      |> or_fail_with("Expected the fields a and c in order")
    }),
    it("reads a composite with no field", fn() {
      // Arrange
      let rows = [type_row(901, "nothing", "c", "C")]

      // Act
      let table = read_types(901, rows)

      // Assert
      table
      |> should
      |> be_ok
      |> extract_catalog_type(type_id: 901)
      |> be_some
      |> be_equal(pg_catalog_type(901, "nothing", Composite([])))
      |> or_fail_with("Expected a composite with no field")
    }),
    it("reads an enum with its labels in order", fn() {
      // Arrange
      let rows = [
        type_row(902, "mood", "e", "E"),
        label_row(902, "1", "sad"),
        label_row(902, "1.5", "calm"),
        label_row(902, "2", "happy"),
      ]

      // Act
      let table = read_types(902, rows)

      // Assert
      table
      |> should
      |> be_ok
      |> extract_catalog_type(type_id: 902)
      |> be_some
      |> be_equal(pg_catalog_type(902, "mood", Enum(["sad", "calm", "happy"])))
      |> or_fail_with("Expected the labels in order")
    }),
    it("reads a domain with its own base type", fn() {
      // Arrange
      let rows = [
        int4_row(),
        type_row_with(903, "positive", "d", "N", #(0, 23, 0, 0)),
      ]

      // Act
      let table = read_types(903, rows)

      // Assert
      table
      |> should
      |> be_ok
      |> extract_catalog_type(type_id: 903)
      |> be_some
      |> be_equal(pg_catalog_type(903, "positive", Domain(23)))
      |> or_fail_with("Expected a domain over int4")
    }),
    it("reads a range with its subtype", fn() {
      // Arrange
      let rows = [
        int4_row(),
        type_row_with(3904, "int4range", "r", "R", #(0, 0, 23, 0)),
      ]

      // Act
      let table = read_types(3904, rows)

      // Assert
      table
      |> should
      |> be_ok
      |> extract_catalog_type(type_id: 3904)
      |> be_some
      |> be_equal(pg_catalog_type(3904, "int4range", Range(23)))
      |> or_fail_with("Expected a range of int4")
    }),
    it("reads a multirange with its range", fn() {
      // Arrange
      let rows = [
        int4_row(),
        type_row_with(3904, "int4range", "r", "R", #(0, 0, 23, 0)),
        type_row_with(4451, "int4multirange", "m", "R", #(0, 0, 0, 3904)),
      ]

      // Act
      let table = read_types(4451, rows)

      // Assert
      table
      |> should
      |> be_ok
      |> extract_catalog_type(type_id: 4451)
      |> be_some
      |> be_equal(pg_catalog_type(4451, "int4multirange", Multirange(3904)))
      |> or_fail_with("Expected a multirange of int4range")
    }),
    it("reads a pseudo-type", fn() {
      // Arrange
      let rows = [type_row(2278, "void", "p", "P")]

      // Act
      let table = read_types(2278, rows)

      // Assert
      table
      |> should
      |> be_ok
      |> extract_catalog_type(type_id: 2278)
      |> be_some
      |> be_equal(pg_catalog_type(2278, "void", Pseudo))
      |> or_fail_with("Expected void as a pseudo-type")
    }),
  ]
}

// Lookups ---------------------------------------------------------------------

fn domain_chain_rows() -> List(List(Cell)) {
  [
    int4_row(),
    type_row_with(3904, "int4range", "r", "R", #(0, 0, 23, 0)),
    type_row_with(910, "inner_domain", "d", "R", #(0, 3904, 0, 0)),
    type_row_with(911, "outer_domain", "d", "R", #(0, 910, 0, 0)),
  ]
}

fn lookup_tests() {
  [
    it("finds no type in an empty table", fn() {
      // Act
      let reason = rejected_lookup(23, catalog_rows([]))
      // Assert
      reason
      |> should
      |> be_ok
      |> be_equal(UnknownType(23))
      |> or_fail_with("Expected the absent type")
    }),
    it("finds no type for an OID that the rows do not have", fn() {
      // Act
      let reason = rejected_lookup(25, catalog_rows([int4_row()]))
      // Assert
      reason
      |> should
      |> be_ok
      |> be_equal(UnknownType(25))
      |> or_fail_with("Expected the missing text type")
    }),
    it("follows a chain of domains to the range at its end", fn() {
      // Act
      let types = read_with_codec(911, domain_chain_rows(), range(int))
      // Assert
      types
      |> should
      |> be_ok
      |> extract_catalog_type(type_id: 3904)
      |> be_some
      |> be_equal(pg_catalog_type(3904, "int4range", Range(23)))
      |> or_fail_with("Expected int4range at the end of the chain")
    }),
    it("reads the underlying type itself when it is not a domain", fn() {
      // Act
      let types = read_with_codec(23, domain_chain_rows(), int)
      // Assert
      types
      |> should
      |> be_ok
      |> extract_catalog_type(type_id: 23)
      |> be_some
      |> be_equal(pg_catalog_type(23, "int4", Base))
      |> or_fail_with("Expected int4 itself")
    }),
    it("finds no underlying type for an OID that the rows do not have", fn() {
      // Act
      let reason = rejected_lookup(25, catalog_rows(domain_chain_rows()))
      // Assert
      reason
      |> should
      |> be_ok
      |> be_equal(UnknownType(25))
      |> or_fail_with("Expected no type for 25")
    }),
  ]
}

fn error_tests() {
  [
    it("refuses a row of another shape", fn() {
      // Arrange
      let row = [text("type"), number(23)]

      // Act
      let outcome = rejected_lookup(23, catalog_rows([row]))

      // Assert
      outcome
      |> should
      |> be_ok
      |> be_equal(UnreadableCatalog(UnreadableRow(row)))
      |> or_fail_with("Expected the row back in the error")
    }),
    it("refuses a binary cell", fn() {
      // Arrange
      let row = [Binary(<<"type">>), number(23)]

      // Act
      let outcome = rejected_lookup(23, catalog_rows([row]))

      // Assert
      outcome
      |> should
      |> be_ok
      |> be_equal(UnreadableCatalog(UnreadableRow(row)))
      |> or_fail_with("Expected the row back in the error")
    }),
    it("refuses a type OID that is not a number", fn() {
      // Arrange
      let row = [
        text("type"),
        text("twenty-three"),
        Null,
        text("pg_catalog"),
        text("int4"),
        text("b"),
        text("N"),
        number(0),
        number(0),
        number(0),
        number(0),
      ]

      // Act
      let outcome = rejected_lookup(23, catalog_rows([row]))

      // Assert
      outcome
      |> should
      |> be_ok
      |> be_equal(UnreadableCatalog(UnreadableRow(row)))
      |> or_fail_with("Expected the row back in the error")
    }),
    it("refuses a name that is not UTF-8", fn() {
      // Arrange
      let row = [
        text("type"),
        number(23),
        Null,
        text("pg_catalog"),
        Text(<<255>>),
        text("b"),
        text("N"),
        number(0),
        number(0),
        number(0),
        number(0),
      ]

      // Act
      let outcome = rejected_lookup(23, catalog_rows([row]))

      // Assert
      outcome
      |> should
      |> be_ok
      |> be_equal(UnreadableCatalog(UnreadableRow(row)))
      |> or_fail_with("Expected the row back in the error")
    }),
    it("refuses a label row with more facts", fn() {
      // Arrange
      let row = [
        text("label"),
        number(902),
        text("1"),
        text("sad"),
        text("more"),
        Null,
        Null,
        Null,
        Null,
        Null,
        Null,
      ]

      // Act
      let outcome = rejected_lookup(23, catalog_rows([row]))

      // Assert
      outcome
      |> should
      |> be_ok
      |> be_equal(UnreadableCatalog(UnreadableRow(row)))
      |> or_fail_with("Expected the row back in the error")
    }),
    it("refuses a field row whose field type is not a number", fn() {
      // Arrange
      let row = [
        text("field"),
        number(900),
        text("1"),
        text("a"),
        text("int4"),
        Null,
        Null,
        Null,
        Null,
        Null,
        Null,
      ]

      // Act
      let outcome = rejected_lookup(23, catalog_rows([row]))

      // Assert
      outcome
      |> should
      |> be_ok
      |> be_equal(UnreadableCatalog(UnreadableRow(row)))
      |> or_fail_with("Expected the row back in the error")
    }),
    it("refuses a type kind that PostgreSQL does not have", fn() {
      // Act
      let outcome =
        rejected_lookup(23, catalog_rows([type_row(920, "strange", "x", "X")]))

      // Assert
      outcome
      |> should
      |> be_ok
      |> be_equal(UnreadableCatalog(UnknownTypeKind(920, "x")))
      |> or_fail_with("Expected the kind x back in the error")
    }),
    it("refuses a part that is not a type of the rows", fn() {
      // Act
      let outcome =
        rejected_lookup(
          23,
          catalog_rows([type_row_with(1007, "_int4", "b", "A", #(23, 0, 0, 0))]),
        )

      // Assert
      outcome
      |> should
      |> be_ok
      |> be_equal(
        UnreadableCatalog(MissingPart(type_id: 1007, part_type_id: 23)),
      )
      |> or_fail_with("Expected the missing element int4")
    }),
    it("refuses a composite field of a type that the rows do not have", fn() {
      // Act
      let outcome =
        rejected_lookup(
          23,
          catalog_rows([
            type_row(900, "pair", "c", "C"),
            field_row(900, "1", "a", 23),
          ]),
        )

      // Assert
      outcome
      |> should
      |> be_ok
      |> be_equal(
        UnreadableCatalog(MissingPart(type_id: 900, part_type_id: 23)),
      )
      |> or_fail_with("Expected the missing field type int4")
    }),
    it("refuses domains whose chain comes back to itself", fn() {
      // Arrange
      let rows = [
        type_row_with(930, "first", "d", "N", #(0, 931, 0, 0)),
        type_row_with(931, "second", "d", "N", #(0, 930, 0, 0)),
      ]

      // Act
      let outcome = rejected_lookup(23, catalog_rows(rows))

      // Assert
      outcome
      |> should
      |> be_ok
      |> be_equal(UnreadableCatalog(CircularDomain(930)))
      |> or_fail_with("Expected the first domain of the circle")
    }),
  ]
}
