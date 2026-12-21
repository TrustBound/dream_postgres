//// Row readers: the check of a reader against the columns of a result,
//// and the read of a row.

import dream_postgres/codec.{float, int, nullable, numeric}
import dream_postgres/error.{
  AmbiguousColumnName, ColumnCountMismatch, ColumnReadTwice, ColumnTypeMismatch,
  DecodeFailed, MixedColumnReaders, NoColumnAtPosition, NoColumnNamed,
  ProtocolViolation, ReaderDependsOnValue, UnexpectedNull, ValueOutOfRange,
}
import dream_postgres/query.{query}
import dream_postgres/raw.{Binary, Null}
import dream_postgres/row.{column, get_column_at, get_column_named, row, single}
import dream_test/matchers.{
  be_equal, be_error, be_none, be_ok, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/described_column.{new}
import fixtures/query_capture.{read_parameters}
import fixtures/type_catalog.{float8, int4, int8}
import fixtures/user_rows.{cells, columns, score_and_id_reader}
import fixtures/value_dependent_readers.{branching, switching}
import gleam/option.{Some}
import matchers/check_row.{check_row}
import matchers/read_row.{read_row}

pub fn tests() -> TestSuite {
  describe("row readers", [
    group("the check", [
      it("gives each column the format of its codec", fn() {
        // Arrange
        let reader = user_rows.reader()

        // Act
        let actual_value =
          read_parameters(
            query(
              "SELECT 7::int4 AS id, 'Ada'::text AS name, 9.5::numeric AS score",
            ),
            reader,
          )

        // Assert
        actual_value
        |> should
        |> be_ok()
        |> be_equal(
          #(#(7, "Ada", "9.5"), <<0:16, 0:16, 3:16, 1:16, 1:16, 1:16>>),
        )
        |> or_fail_with(
          "Expected the binary format for each of the three columns",
        )
      }),
      it("gives text to the columns a reader leaves unread", fn() {
        // Arrange
        let reader = score_and_id_reader()

        // Act
        let actual_value =
          read_parameters(
            query(
              "SELECT 7::int4 AS id, 'Ada'::text AS name, 9.5::numeric AS score",
            ),
            reader,
          )

        // Assert
        actual_value
        |> should
        |> be_ok()
        |> be_equal(#(#("9.5", 7), <<0:16, 0:16, 3:16, 1:16, 0:16, 1:16>>))
        |> or_fail_with("Expected the text format for the unread name column")
      }),
      it("refuses a reader of fewer columns than the result", fn() {
        // Arrange
        let reader = single(int)

        // Act
        let actual_value =
          reader
          |> should
          |> check_row(columns())

        // Assert
        actual_value
        |> be_error()
        |> be_equal(ColumnCountMismatch(expected: 1, got: 3))
        |> or_fail_with("Expected a count mismatch of 1 read and 3 columns")
      }),
      it("refuses a reader of more columns than the result", fn() {
        // Arrange
        let reader = user_rows.reader()

        // Act
        let actual_value =
          reader
          |> should
          |> check_row([new("id", int4())])

        // Assert
        actual_value
        |> be_error()
        |> be_equal(ColumnCountMismatch(expected: 3, got: 1))
        |> or_fail_with("Expected a count mismatch of 3 reads and 1 column")
      }),
      it("refuses a codec that does not take the column's type", fn() {
        // Arrange
        let reader = {
          use id <- column(int)
          use name <- column(int)
          use score <- column(numeric)
          row(#(id, name, score))
        }

        // Act
        let actual_value =
          reader
          |> should
          |> check_row(columns())

        // Assert
        actual_value
        |> be_error()
        |> be_equal(ColumnTypeMismatch(
          position: 2,
          name: "name",
          database_type: "text",
          codec: "int",
        ))
        |> or_fail_with("Expected a type mismatch of the text column 2 and int")
      }),
      it("refuses a position past the last column", fn() {
        // Arrange
        let reader = get_column_at(4, int, row)

        // Act
        let actual_value =
          reader
          |> should
          |> check_row(columns())

        // Assert
        actual_value
        |> be_error()
        |> be_equal(NoColumnAtPosition(position: 4, columns: 3))
        |> or_fail_with("Expected no column at the position 4 of 3 columns")
      }),
      it("refuses the position 0", fn() {
        // Arrange
        let reader = get_column_at(0, int, row)

        // Act
        let actual_value =
          reader
          |> should
          |> check_row(columns())

        // Assert
        actual_value
        |> be_error()
        |> be_equal(NoColumnAtPosition(position: 0, columns: 3))
        |> or_fail_with("Expected no column at the position 0 of 3 columns")
      }),
      it("refuses a name that no column has", fn() {
        // Arrange
        let reader = get_column_named("email", codec.text, row)

        // Act
        let actual_value =
          reader
          |> should
          |> check_row(columns())

        // Assert
        actual_value
        |> be_error()
        |> be_equal(NoColumnNamed("email"))
        |> or_fail_with("Expected no column named email")
      }),
      it("refuses a name that two columns have", fn() {
        // Arrange
        let reader = get_column_named("id", int, row)

        // Act
        let actual_value =
          reader
          |> should
          |> check_row([
            new("id", int4()),
            new("id", int4()),
          ])

        // Assert
        actual_value
        |> be_error()
        |> be_equal(AmbiguousColumnName(name: "id", count: 2))
        |> or_fail_with("Expected the name id of two columns to be ambiguous")
      }),
      it("refuses a column read two times", fn() {
        // Arrange
        let reader = {
          use first <- get_column_at(1, int)
          use second <- get_column_named("id", int)
          row(#(first, second))
        }

        // Act
        let actual_value =
          reader
          |> should
          |> check_row(columns())

        // Assert
        actual_value
        |> be_error()
        |> be_equal(ColumnReadTwice(position: 1, name: "id"))
        |> or_fail_with("Expected the column 1 (id) to be read two times")
      }),
      it("refuses a reader that mixes column with column_at", fn() {
        // Arrange
        let reader = {
          use id <- column(int)
          use name <- get_column_at(2, codec.text)
          row(#(id, name))
        }

        // Act
        let actual_value =
          reader
          |> should
          |> check_row(columns())

        // Assert
        actual_value
        |> be_error()
        |> be_equal(MixedColumnReaders)
        |> or_fail_with("Expected MixedColumnReaders for column with column_at")
      }),
    ]),
    group("the read", [
      it("reads every column in order", fn() {
        // Arrange
        let reader = user_rows.reader()

        // Act
        let actual_value =
          reader
          |> should
          |> read_row(columns(), cells())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(#(7, "Ada", "9.5"))
        |> or_fail_with("Expected the row 7, Ada, 9.5")
      }),
      it("reads columns by position and by name", fn() {
        // Arrange
        let reader = score_and_id_reader()

        // Act
        let actual_value =
          reader
          |> should
          |> read_row(columns(), cells())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(#("9.5", 7))
        |> or_fail_with(
          "Expected the score 9.5 by position and the id 7 by name",
        )
      }),
      it("reads a single column", fn() {
        // Arrange
        let reader = single(int)

        // Act
        let actual_value =
          reader
          |> should
          |> read_row([new("count", int8())], [
            Binary(<<42:size(64)>>),
          ])

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(42)
        |> or_fail_with("Expected the int8 value 42")
      }),
      it("gives UnexpectedNull for a NULL the codec does not take", fn() {
        // Arrange
        let reader = user_rows.reader()

        // Act
        let actual_value =
          reader
          |> should
          |> read_row(columns(), [
            Null,
            Binary(<<"Ada":utf8>>),
            Binary(<<2:16, 0:16, 0:16, 1:16, 9:16, 5000:16>>),
          ])

        // Assert
        actual_value
        |> be_error()
        |> be_equal(UnexpectedNull(position: 1, name: "id"))
        |> or_fail_with("Expected UnexpectedNull for the NULL id in column 1")
      }),
      it("reads a NULL with a nullable codec", fn() {
        // Arrange
        let reader = single(nullable(codec.text))

        // Act
        let actual_value =
          reader
          |> should
          |> read_row([new("note", type_catalog.text())], [Null])

        // Assert
        actual_value
        |> be_ok()
        |> be_none()
        |> or_fail_with("Expected None for the NULL note")
      }),
      it("gives ValueOutOfRange for a value the codec cannot hold", fn() {
        // Arrange
        let reader = single(float)

        // Act
        let actual_value =
          reader
          |> should
          |> read_row([new("ratio", float8())], [
            Binary(<<0x7FF8000000000000:size(64)>>),
          ])

        // Assert
        actual_value
        |> be_error()
        |> be_equal(ValueOutOfRange(position: 1, name: "ratio", value: "NaN"))
        |> or_fail_with("Expected ValueOutOfRange for the float8 NaN")
      }),
      it("gives DecodeFailed for bytes the codec cannot read", fn() {
        // Arrange
        let reader = single(int)

        // Act
        let actual_value =
          reader
          |> should
          |> read_row([new("id", int4())], [
            Binary(<<1, 2, 3>>),
          ])

        // Assert
        actual_value
        |> be_error()
        |> be_equal(DecodeFailed(
          position: 1,
          name: "id",
          reason: "3 bytes are not a int4 value",
        ))
        |> or_fail_with("Expected DecodeFailed for 3 bytes of an int4")
      }),
      it("refuses a row with fewer values than the result has columns", fn() {
        // Arrange
        let reader = user_rows.reader()

        // Act
        let actual_value =
          reader
          |> should
          |> read_row(columns(), [Binary(<<7:size(32)>>)])

        // Assert
        actual_value
        |> be_error()
        |> be_equal(ProtocolViolation(
          "a row has 1 values, and the result has 3 columns",
        ))
        |> or_fail_with(
          "Expected a protocol violation for 1 value of 3 columns",
        )
      }),
      it("reads a branching reader on the branch its check saw", fn() {
        // Arrange
        let reader = branching()

        // Act
        let actual_value =
          reader
          |> should
          |> read_row(
            [
              new("kind", int4()),
              new("name", type_catalog.text()),
            ],
            [Binary(<<0:size(32)>>), Binary(<<"Ada":utf8>>)],
          )

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(#(0, Some("Ada")))
        |> or_fail_with("Expected the kind 0 and the name Ada")
      }),
      it("refuses a reader that stops early for a value", fn() {
        // Arrange
        let reader = branching()

        // Act
        let actual_value =
          reader
          |> should
          |> read_row(
            [
              new("kind", int4()),
              new("name", type_catalog.text()),
            ],
            [Binary(<<1:size(32)>>), Binary(<<"Ada":utf8>>)],
          )

        // Assert
        actual_value
        |> be_error()
        |> be_equal(ReaderDependsOnValue(read: 2))
        |> or_fail_with(
          "Expected ReaderDependsOnValue at read 2 for the kind 1",
        )
      }),
      it("refuses a reader that changes its codec for a value", fn() {
        // Arrange
        let reader = switching()

        // Act
        let actual_value =
          reader
          |> should
          |> read_row(
            [
              new("kind", int4()),
              new("name", type_catalog.text()),
            ],
            [Binary(<<1:size(32)>>), Binary(<<"Ada":utf8>>)],
          )

        // Assert
        actual_value
        |> be_error()
        |> be_equal(ReaderDependsOnValue(read: 2))
        |> or_fail_with(
          "Expected ReaderDependsOnValue at read 2 for a new codec",
        )
      }),
    ]),
  ])
}
