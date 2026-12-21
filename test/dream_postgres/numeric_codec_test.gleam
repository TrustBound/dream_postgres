//// The numeric codec against the exact bytes of PostgreSQL's binary
//// format: the bytes that numeric_in and numeric_send give for a text, and
//// the text that numeric_recv and numeric_out give for the bytes.

import dream_postgres/codec.{get_codec_placeholder}
import dream_postgres/error.{DecodeFailed, UnexpectedNull}
import dream_postgres/raw.{Binary, Null}
import dream_test/matchers.{
  be_equal, be_error, be_false, be_ok, be_true, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/numeric_examples.{negative_sign, numeric_value, positive_sign}
import fixtures/type_catalog.{int4}
import gleam/string.{repeat}
import matchers/accept_type.{accept_type}
import matchers/be_repeated_text.{be_repeated_text}
import matchers/decode_as.{decode_as}
import matchers/encode_as.{encode_as}

pub fn tests() -> TestSuite {
  describe("numeric codec", [
    group("codec", [
      it("takes numeric", fn() {
        // Arrange
        let subject = codec.numeric

        // Act
        let actual_value =
          subject
          |> should
          |> accept_type(type_catalog.numeric())

        // Assert
        actual_value
        |> be_true()
        |> or_fail_with("Expected the numeric codec to take numeric")
      }),
      it("refuses int4", fn() {
        // Arrange
        let subject = codec.numeric

        // Act
        let actual_value =
          subject
          |> should
          |> accept_type(int4())

        // Assert
        actual_value
        |> be_false()
        |> or_fail_with("Expected the numeric codec to refuse int4")
      }),
      it("uses the binary format", fn() {
        // Arrange
        let subject = codec.numeric

        // Act
        let format =
          "9.5" |> should |> encode_as(subject, type_catalog.numeric())

        // Assert
        format
        |> be_ok()
        |> be_equal(Binary(<<2:16, 0:16, 0:16, 1:16, 9:16, 5000:16>>))
        |> or_fail_with("Expected the numeric codec to use the binary format")
      }),
      it("has the placeholder 0", fn() {
        // Arrange
        let subject = codec.numeric

        // Act
        let placeholder = get_codec_placeholder(subject)

        // Assert
        placeholder
        |> should
        |> be_equal("0")
        |> or_fail_with("Expected the placeholder 0")
      }),
    ]),
    group("writing", [
      it("writes the text \"0\" as its numeric value", fn() {
        // Act
        let actual_value =
          "0"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(0, positive_sign, 0, [])))
        |> or_fail_with("Expected the bytes of the value \"0\"")
      }),
      it("writes the text \"1\" as its numeric value", fn() {
        // Act
        let actual_value =
          "1"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(0, positive_sign, 0, [1])))
        |> or_fail_with("Expected the bytes of the value \"1\"")
      }),
      it("writes the text \"-1\" as its numeric value", fn() {
        // Act
        let actual_value =
          "-1"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(0, negative_sign, 0, [1])))
        |> or_fail_with("Expected the bytes of the value \"-1\"")
      }),
      it("writes the text \"1234.5600\" as its numeric value", fn() {
        // Act
        let actual_value =
          "1234.5600"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(0, positive_sign, 4, [1234, 5600])))
        |> or_fail_with("Expected the bytes of the value \"1234.5600\"")
      }),
      it("writes the text \"0.0001\" as its numeric value", fn() {
        // Act
        let actual_value =
          "0.0001"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(-1, positive_sign, 4, [1])))
        |> or_fail_with("Expected the bytes of the value \"0.0001\"")
      }),
      it("writes the text \"100000000\" as its numeric value", fn() {
        // Act
        let actual_value =
          "100000000"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(2, positive_sign, 0, [1])))
        |> or_fail_with("Expected the bytes of the value \"100000000\"")
      }),
      it("writes the text \"1e-20\" as its numeric value", fn() {
        // Act
        let actual_value =
          "1e-20"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(-5, positive_sign, 20, [1])))
        |> or_fail_with("Expected the bytes of the value \"1e-20\"")
      }),
      it(
        "writes the text \"12345678901234567890.123456789\" as its numeric value",
        fn() {
          // Act
          let actual_value =
            "12345678901234567890.123456789"
            |> should
            |> encode_as(codec.numeric, type_catalog.numeric())

          // Assert
          actual_value
          |> be_ok()
          |> be_equal(
            Binary(
              numeric_value(4, positive_sign, 9, [
                1234, 5678, 9012, 3456, 7890, 1234, 5678, 9000,
              ]),
            ),
          )
          |> or_fail_with(
            "Expected the bytes of the value \"12345678901234567890.123456789\"",
          )
        },
      ),
      it("writes the text \"NaN\" as its numeric value", fn() {
        // Act
        let actual_value =
          "NaN"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(<<0:16, 0:16, 0xC000:16, 0:16>>))
        |> or_fail_with("Expected the bytes of the value \"NaN\"")
      }),
      it("writes the text \" nan \" as its numeric value", fn() {
        // Act
        let actual_value =
          " nan "
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(<<0:16, 0:16, 0xC000:16, 0:16>>))
        |> or_fail_with("Expected the bytes of the value \" nan \"")
      }),
      it("writes the text \"Infinity\" as its numeric value", fn() {
        // Act
        let actual_value =
          "Infinity"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(<<0:16, 0:16, 0xD000:16, 0:16>>))
        |> or_fail_with("Expected the bytes of the value \"Infinity\"")
      }),
      it("writes the text \"+INFINITY\" as its numeric value", fn() {
        // Act
        let actual_value =
          "+INFINITY"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(<<0:16, 0:16, 0xD000:16, 0:16>>))
        |> or_fail_with("Expected the bytes of the value \"+INFINITY\"")
      }),
      it("writes the text \"inf\" as its numeric value", fn() {
        // Act
        let actual_value =
          "inf"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(<<0:16, 0:16, 0xD000:16, 0:16>>))
        |> or_fail_with("Expected the bytes of the value \"inf\"")
      }),
      it("writes the text \"-Infinity\" as its numeric value", fn() {
        // Act
        let actual_value =
          "-Infinity"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(<<0:16, 0:16, 0xF000:16, 0:16>>))
        |> or_fail_with("Expected the bytes of the value \"-Infinity\"")
      }),
      it("writes the text \"-InF\" as its numeric value", fn() {
        // Act
        let actual_value =
          "-InF"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(<<0:16, 0:16, 0xF000:16, 0:16>>))
        |> or_fail_with("Expected the bytes of the value \"-InF\"")
      }),
      it("writes the text \"1.5E+3\" as its numeric value", fn() {
        // Act
        let actual_value =
          "1.5E+3"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(0, positive_sign, 0, [1500])))
        |> or_fail_with("Expected the bytes of the value \"1.5E+3\"")
      }),
      it("writes the text \"15e-1\" as its numeric value", fn() {
        // Act
        let actual_value =
          "15e-1"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(0, positive_sign, 1, [1, 5000])))
        |> or_fail_with("Expected the bytes of the value \"15e-1\"")
      }),
      it("writes the text \"1_000_000\" as its numeric value", fn() {
        // Act
        let actual_value =
          "1_000_000"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(1, positive_sign, 0, [100])))
        |> or_fail_with("Expected the bytes of the value \"1_000_000\"")
      }),
      it("writes the text \"1_2.3_4e1_0\" as its numeric value", fn() {
        // Act
        let actual_value =
          "1_2.3_4e1_0"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(2, positive_sign, 0, [1234])))
        |> or_fail_with("Expected the bytes of the value \"1_2.3_4e1_0\"")
      }),
      it("writes the text \"-0.00\" as its numeric value", fn() {
        // Act
        let actual_value =
          "-0.00"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(0, positive_sign, 2, [])))
        |> or_fail_with("Expected the bytes of the value \"-0.00\"")
      }),
      it("writes the text \"0e-5\" as its numeric value", fn() {
        // Act
        let actual_value =
          "0e-5"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(0, positive_sign, 5, [])))
        |> or_fail_with("Expected the bytes of the value \"0e-5\"")
      }),
      it("writes the text \" \\t+.5\\n \" as its numeric value", fn() {
        // Act
        let actual_value =
          " \t+.5\n "
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(-1, positive_sign, 1, [5000])))
        |> or_fail_with("Expected the bytes of the value \" \\t+.5\\n \"")
      }),
      it("writes the text \"5.\" as its numeric value", fn() {
        // Act
        let actual_value =
          "5."
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(0, positive_sign, 0, [5])))
        |> or_fail_with("Expected the bytes of the value \"5.\"")
      }),
      it("writes the text \"1.e2\" as its numeric value", fn() {
        // Act
        let actual_value =
          "1.e2"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(0, positive_sign, 0, [100])))
        |> or_fail_with("Expected the bytes of the value \"1.e2\"")
      }),
      it("writes the text \"000123.4500\" as its numeric value", fn() {
        // Act
        let actual_value =
          "000123.4500"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(0, positive_sign, 4, [123, 4500])))
        |> or_fail_with("Expected the bytes of the value \"000123.4500\"")
      }),
      it("writes the text \"0x1F\" as its numeric value", fn() {
        // Act
        let actual_value =
          "0x1F"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(0, positive_sign, 0, [31])))
        |> or_fail_with("Expected the bytes of the value \"0x1F\"")
      }),
      it("writes the text \"-0X_f_F\" as its numeric value", fn() {
        // Act
        let actual_value =
          "-0X_f_F"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(0, negative_sign, 0, [255])))
        |> or_fail_with("Expected the bytes of the value \"-0X_f_F\"")
      }),
      it("writes the text \"0o17\" as its numeric value", fn() {
        // Act
        let actual_value =
          "0o17"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(0, positive_sign, 0, [15])))
        |> or_fail_with("Expected the bytes of the value \"0o17\"")
      }),
      it("writes the text \"0O1_7\" as its numeric value", fn() {
        // Act
        let actual_value =
          "0O1_7"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(0, positive_sign, 0, [15])))
        |> or_fail_with("Expected the bytes of the value \"0O1_7\"")
      }),
      it("writes the text \"0b101 \" as its numeric value", fn() {
        // Act
        let actual_value =
          "0b101 "
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(0, positive_sign, 0, [5])))
        |> or_fail_with("Expected the bytes of the value \"0b101 \"")
      }),
      it("writes the text \"0B1\" as its numeric value", fn() {
        // Act
        let actual_value =
          "0B1"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(0, positive_sign, 0, [1])))
        |> or_fail_with("Expected the bytes of the value \"0B1\"")
      }),
      it("writes the text \"-0x0\" as its numeric value", fn() {
        // Act
        let actual_value =
          "-0x0"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(0, positive_sign, 0, [])))
        |> or_fail_with("Expected the bytes of the value \"-0x0\"")
      }),
      it(
        "writes the text \"0xFFFFFFFFFFFFFFFFFFFF\" as its numeric value",
        fn() {
          // Act
          let actual_value =
            "0xFFFFFFFFFFFFFFFFFFFF"
            |> should
            |> encode_as(codec.numeric, type_catalog.numeric())

          // Assert
          actual_value
          |> be_ok()
          |> be_equal(
            Binary(
              numeric_value(6, positive_sign, 0, [
                1,
                2089,
                2581,
                9614,
                6291,
                7470,
                6175,
              ]),
            ),
          )
          |> or_fail_with(
            "Expected the bytes of the value \"0xFFFFFFFFFFFFFFFFFFFF\"",
          )
        },
      ),
      it("writes the text \"1e-16383\" as its numeric value", fn() {
        // Act
        let actual_value =
          "1e-16383"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(-4096, positive_sign, 16_383, [10])))
        |> or_fail_with("Expected the bytes of the value \"1e-16383\"")
      }),
      it("writes the text \"1e131071\" as its numeric value", fn() {
        // Act
        let actual_value =
          "1e131071"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal(Binary(numeric_value(32_767, positive_sign, 0, [1000])))
        |> or_fail_with("Expected the bytes of the value \"1e131071\"")
      }),
    ]),
    group("reading", [
      it("reads the numeric value of \"0\" as its text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(0, positive_sign, 0, []))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("0")
        |> or_fail_with("Expected the text \"0\"")
      }),
      it("reads the numeric value of \"1\" as its text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(0, positive_sign, 0, [1]))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("1")
        |> or_fail_with("Expected the text \"1\"")
      }),
      it("reads the numeric value of \"-1\" as its text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(0, negative_sign, 0, [1]))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("-1")
        |> or_fail_with("Expected the text \"-1\"")
      }),
      it("reads the numeric value of \"1234.5600\" as its text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(0, positive_sign, 4, [1234, 5600]))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("1234.5600")
        |> or_fail_with("Expected the text \"1234.5600\"")
      }),
      it("reads the numeric value of \"0.0001\" as its text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(-1, positive_sign, 4, [1]))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("0.0001")
        |> or_fail_with("Expected the text \"0.0001\"")
      }),
      it("reads the numeric value of \"100000000\" as its text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(2, positive_sign, 0, [1]))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("100000000")
        |> or_fail_with("Expected the text \"100000000\"")
      }),
      it("reads the numeric value of \"1e-20\" as its text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(-5, positive_sign, 20, [1]))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("0.00000000000000000001")
        |> or_fail_with("Expected the text \"0.00000000000000000001\"")
      }),
      it(
        "reads the numeric value of \"12345678901234567890.123456789\" as its text",
        fn() {
          // Act
          let actual_value =
            Binary(
              numeric_value(4, positive_sign, 9, [
                1234, 5678, 9012, 3456, 7890, 1234, 5678, 9000,
              ]),
            )
            |> should
            |> decode_as(codec.numeric, type_catalog.numeric())

          // Assert
          actual_value
          |> be_ok()
          |> be_equal("12345678901234567890.123456789")
          |> or_fail_with(
            "Expected the text \"12345678901234567890.123456789\"",
          )
        },
      ),
      it("reads the numeric value of \"NaN\" as its text", fn() {
        // Act
        let actual_value =
          Binary(<<0:16, 0:16, 0xC000:16, 0:16>>)
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("NaN")
        |> or_fail_with("Expected the text \"NaN\"")
      }),
      it("reads the numeric value of \" nan \" as its text", fn() {
        // Act
        let actual_value =
          Binary(<<0:16, 0:16, 0xC000:16, 0:16>>)
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("NaN")
        |> or_fail_with("Expected the text \"NaN\"")
      }),
      it("reads the numeric value of \"Infinity\" as its text", fn() {
        // Act
        let actual_value =
          Binary(<<0:16, 0:16, 0xD000:16, 0:16>>)
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("Infinity")
        |> or_fail_with("Expected the text \"Infinity\"")
      }),
      it("reads the numeric value of \"+INFINITY\" as its text", fn() {
        // Act
        let actual_value =
          Binary(<<0:16, 0:16, 0xD000:16, 0:16>>)
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("Infinity")
        |> or_fail_with("Expected the text \"Infinity\"")
      }),
      it("reads the numeric value of \"inf\" as its text", fn() {
        // Act
        let actual_value =
          Binary(<<0:16, 0:16, 0xD000:16, 0:16>>)
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("Infinity")
        |> or_fail_with("Expected the text \"Infinity\"")
      }),
      it("reads the numeric value of \"-Infinity\" as its text", fn() {
        // Act
        let actual_value =
          Binary(<<0:16, 0:16, 0xF000:16, 0:16>>)
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("-Infinity")
        |> or_fail_with("Expected the text \"-Infinity\"")
      }),
      it("reads the numeric value of \"-InF\" as its text", fn() {
        // Act
        let actual_value =
          Binary(<<0:16, 0:16, 0xF000:16, 0:16>>)
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("-Infinity")
        |> or_fail_with("Expected the text \"-Infinity\"")
      }),
      it("reads the numeric value of \"1.5E+3\" as its text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(0, positive_sign, 0, [1500]))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("1500")
        |> or_fail_with("Expected the text \"1500\"")
      }),
      it("reads the numeric value of \"15e-1\" as its text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(0, positive_sign, 1, [1, 5000]))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("1.5")
        |> or_fail_with("Expected the text \"1.5\"")
      }),
      it("reads the numeric value of \"1_000_000\" as its text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(1, positive_sign, 0, [100]))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("1000000")
        |> or_fail_with("Expected the text \"1000000\"")
      }),
      it("reads the numeric value of \"1_2.3_4e1_0\" as its text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(2, positive_sign, 0, [1234]))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("123400000000")
        |> or_fail_with("Expected the text \"123400000000\"")
      }),
      it("reads the numeric value of \"-0.00\" as its text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(0, positive_sign, 2, []))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("0.00")
        |> or_fail_with("Expected the text \"0.00\"")
      }),
      it("reads the numeric value of \"0e-5\" as its text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(0, positive_sign, 5, []))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("0.00000")
        |> or_fail_with("Expected the text \"0.00000\"")
      }),
      it("reads the numeric value of \" \\t+.5\\n \" as its text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(-1, positive_sign, 1, [5000]))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("0.5")
        |> or_fail_with("Expected the text \"0.5\"")
      }),
      it("reads the numeric value of \"5.\" as its text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(0, positive_sign, 0, [5]))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("5")
        |> or_fail_with("Expected the text \"5\"")
      }),
      it("reads the numeric value of \"1.e2\" as its text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(0, positive_sign, 0, [100]))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("100")
        |> or_fail_with("Expected the text \"100\"")
      }),
      it("reads the numeric value of \"000123.4500\" as its text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(0, positive_sign, 4, [123, 4500]))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("123.4500")
        |> or_fail_with("Expected the text \"123.4500\"")
      }),
      it("reads the numeric value of \"0x1F\" as its text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(0, positive_sign, 0, [31]))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("31")
        |> or_fail_with("Expected the text \"31\"")
      }),
      it("reads the numeric value of \"-0X_f_F\" as its text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(0, negative_sign, 0, [255]))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("-255")
        |> or_fail_with("Expected the text \"-255\"")
      }),
      it("reads the numeric value of \"0o17\" as its text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(0, positive_sign, 0, [15]))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("15")
        |> or_fail_with("Expected the text \"15\"")
      }),
      it("reads the numeric value of \"0O1_7\" as its text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(0, positive_sign, 0, [15]))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("15")
        |> or_fail_with("Expected the text \"15\"")
      }),
      it("reads the numeric value of \"0b101 \" as its text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(0, positive_sign, 0, [5]))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("5")
        |> or_fail_with("Expected the text \"5\"")
      }),
      it("reads the numeric value of \"0B1\" as its text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(0, positive_sign, 0, [1]))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("1")
        |> or_fail_with("Expected the text \"1\"")
      }),
      it("reads the numeric value of \"-0x0\" as its text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(0, positive_sign, 0, []))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("0")
        |> or_fail_with("Expected the text \"0\"")
      }),
      it(
        "reads the numeric value of \"0xFFFFFFFFFFFFFFFFFFFF\" as its text",
        fn() {
          // Act
          let actual_value =
            Binary(
              numeric_value(6, positive_sign, 0, [
                1,
                2089,
                2581,
                9614,
                6291,
                7470,
                6175,
              ]),
            )
            |> should
            |> decode_as(codec.numeric, type_catalog.numeric())

          // Assert
          actual_value
          |> be_ok()
          |> be_equal("1208925819614629174706175")
          |> or_fail_with("Expected the text \"1208925819614629174706175\"")
        },
      ),
      it("reads the numeric value of \"1e-16383\" as its full text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(-4096, positive_sign, 16_383, [10]))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_repeated_text(
          prefix: "0.",
          character: "0",
          count: 16_382,
          suffix: "1",
        )
        |> or_fail_with("Expected a decimal point, 16382 zeros and a one")
      }),
      it("reads the numeric value of \"1e131071\" as its full text", fn() {
        // Act
        let actual_value =
          Binary(numeric_value(32_767, positive_sign, 0, [1000]))
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_repeated_text(
          prefix: "1",
          character: "0",
          count: 131_071,
          suffix: "",
        )
        |> or_fail_with("Expected a one and 131071 zeros")
      }),
      it("cuts off the digits past the display scale", fn() {
        // Arrange
        let cell = Binary(numeric_value(-1, positive_sign, 2, [1234]))

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("0.12")
        |> or_fail_with("Expected 0.1234 cut to the display scale 2")
      }),
      it("writes no sign for a negative value cut to zero", fn() {
        // Arrange
        let cell = Binary(numeric_value(0, negative_sign, 1, [0, 1]))

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("0.0")
        |> or_fail_with("Expected -0.0001 cut to 0.0 with no sign")
      }),
      it("keeps the sign of a negative value cut to a nonzero value", fn() {
        // Arrange
        let cell = Binary(numeric_value(0, negative_sign, 2, [1, 5000]))

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("-1.50")
        |> or_fail_with("Expected -1.5 with the display scale 2")
      }),
      it("reads a value far below the display scale as zero", fn() {
        // Arrange
        let cell = Binary(numeric_value(-3, positive_sign, 2, [5]))

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("0.00")
        |> or_fail_with("Expected a value far below 0.01 to read as 0.00")
      }),
      it("reads a leading zero digit", fn() {
        // Arrange
        let cell = Binary(numeric_value(1, positive_sign, 0, [0, 5]))

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("5")
        |> or_fail_with("Expected a leading zero digit to read as 5")
      }),
      it("reads NaN with digits", fn() {
        // Arrange
        let cell = Binary(<<1:16, 3:16, 0xC000:16, 2:16, 7:16>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_ok()
        |> be_equal("NaN")
        |> or_fail_with("Expected NaN, with its digits not read")
      }),
    ]),
    group("refusing texts", [
      it("refuses the text \"\" as no number", fn() {
        // Act
        let actual_value =
          ""
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"\" is not a numeric value")
        |> or_fail_with("Expected the text \"\" to be refused")
      }),
      it("refuses the text \" \" as no number", fn() {
        // Act
        let actual_value =
          " "
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\" \" is not a numeric value")
        |> or_fail_with("Expected the text \" \" to be refused")
      }),
      it("refuses the text \".\" as no number", fn() {
        // Act
        let actual_value =
          "."
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\".\" is not a numeric value")
        |> or_fail_with("Expected the text \".\" to be refused")
      }),
      it("refuses the text \"+\" as no number", fn() {
        // Act
        let actual_value =
          "+"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"+\" is not a numeric value")
        |> or_fail_with("Expected the text \"+\" to be refused")
      }),
      it("refuses the text \"-\" as no number", fn() {
        // Act
        let actual_value =
          "-"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"-\" is not a numeric value")
        |> or_fail_with("Expected the text \"-\" to be refused")
      }),
      it("refuses the text \"1.2.3\" as no number", fn() {
        // Act
        let actual_value =
          "1.2.3"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"1.2.3\" is not a numeric value")
        |> or_fail_with("Expected the text \"1.2.3\" to be refused")
      }),
      it("refuses the text \"12a\" as no number", fn() {
        // Act
        let actual_value =
          "12a"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"12a\" is not a numeric value")
        |> or_fail_with("Expected the text \"12a\" to be refused")
      }),
      it("refuses the text \"1e\" as no number", fn() {
        // Act
        let actual_value =
          "1e"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"1e\" is not a numeric value")
        |> or_fail_with("Expected the text \"1e\" to be refused")
      }),
      it("refuses the text \"e5\" as no number", fn() {
        // Act
        let actual_value =
          "e5"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"e5\" is not a numeric value")
        |> or_fail_with("Expected the text \"e5\" to be refused")
      }),
      it("refuses the text \"--1\" as no number", fn() {
        // Act
        let actual_value =
          "--1"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"--1\" is not a numeric value")
        |> or_fail_with("Expected the text \"--1\" to be refused")
      }),
      it("refuses the text \"+-1\" as no number", fn() {
        // Act
        let actual_value =
          "+-1"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"+-1\" is not a numeric value")
        |> or_fail_with("Expected the text \"+-1\" to be refused")
      }),
      it("refuses the text \"1e+\" as no number", fn() {
        // Act
        let actual_value =
          "1e+"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"1e+\" is not a numeric value")
        |> or_fail_with("Expected the text \"1e+\" to be refused")
      }),
      it("refuses the text \"1e-\" as no number", fn() {
        // Act
        let actual_value =
          "1e-"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"1e-\" is not a numeric value")
        |> or_fail_with("Expected the text \"1e-\" to be refused")
      }),
      it("refuses the text \"-nan\" as no number", fn() {
        // Act
        let actual_value =
          "-nan"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"-nan\" is not a numeric value")
        |> or_fail_with("Expected the text \"-nan\" to be refused")
      }),
      it("refuses the text \"+NaN\" as no number", fn() {
        // Act
        let actual_value =
          "+NaN"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"+NaN\" is not a numeric value")
        |> or_fail_with("Expected the text \"+NaN\" to be refused")
      }),
      it("refuses the text \"nanx\" as no number", fn() {
        // Act
        let actual_value =
          "nanx"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"nanx\" is not a numeric value")
        |> or_fail_with("Expected the text \"nanx\" to be refused")
      }),
      it("refuses the text \"infinit\" as no number", fn() {
        // Act
        let actual_value =
          "infinit"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"infinit\" is not a numeric value")
        |> or_fail_with("Expected the text \"infinit\" to be refused")
      }),
      it("refuses the text \"infinityx\" as no number", fn() {
        // Act
        let actual_value =
          "infinityx"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"infinityx\" is not a numeric value")
        |> or_fail_with("Expected the text \"infinityx\" to be refused")
      }),
      it("refuses the text \"-infx\" as no number", fn() {
        // Act
        let actual_value =
          "-infx"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"-infx\" is not a numeric value")
        |> or_fail_with("Expected the text \"-infx\" to be refused")
      }),
      it("refuses the text \"1._5\" as no number", fn() {
        // Act
        let actual_value =
          "1._5"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"1._5\" is not a numeric value")
        |> or_fail_with("Expected the text \"1._5\" to be refused")
      }),
      it("refuses the text \"._5\" as no number", fn() {
        // Act
        let actual_value =
          "._5"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"._5\" is not a numeric value")
        |> or_fail_with("Expected the text \"._5\" to be refused")
      }),
      it("refuses the text \"1_\" as no number", fn() {
        // Act
        let actual_value =
          "1_"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"1_\" is not a numeric value")
        |> or_fail_with("Expected the text \"1_\" to be refused")
      }),
      it("refuses the text \"_1\" as no number", fn() {
        // Act
        let actual_value =
          "_1"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"_1\" is not a numeric value")
        |> or_fail_with("Expected the text \"_1\" to be refused")
      }),
      it("refuses the text \"1__0\" as no number", fn() {
        // Act
        let actual_value =
          "1__0"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"1__0\" is not a numeric value")
        |> or_fail_with("Expected the text \"1__0\" to be refused")
      }),
      it("refuses the text \"1_.5\" as no number", fn() {
        // Act
        let actual_value =
          "1_.5"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"1_.5\" is not a numeric value")
        |> or_fail_with("Expected the text \"1_.5\" to be refused")
      }),
      it("refuses the text \"1e_5\" as no number", fn() {
        // Act
        let actual_value =
          "1e_5"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"1e_5\" is not a numeric value")
        |> or_fail_with("Expected the text \"1e_5\" to be refused")
      }),
      it("refuses the text \"1e5_\" as no number", fn() {
        // Act
        let actual_value =
          "1e5_"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"1e5_\" is not a numeric value")
        |> or_fail_with("Expected the text \"1e5_\" to be refused")
      }),
      it("refuses the text \"1e5.5\" as no number", fn() {
        // Act
        let actual_value =
          "1e5.5"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"1e5.5\" is not a numeric value")
        |> or_fail_with("Expected the text \"1e5.5\" to be refused")
      }),
      it("refuses the text \"abc\" as no number", fn() {
        // Act
        let actual_value =
          "abc"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"abc\" is not a numeric value")
        |> or_fail_with("Expected the text \"abc\" to be refused")
      }),
      it("refuses the text \"1 2\" as no number", fn() {
        // Act
        let actual_value =
          "1 2"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"1 2\" is not a numeric value")
        |> or_fail_with("Expected the text \"1 2\" to be refused")
      }),
      it("refuses the text \"0x\" as no number", fn() {
        // Act
        let actual_value =
          "0x"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"0x\" is not a numeric value")
        |> or_fail_with("Expected the text \"0x\" to be refused")
      }),
      it("refuses the text \"0x_\" as no number", fn() {
        // Act
        let actual_value =
          "0x_"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"0x_\" is not a numeric value")
        |> or_fail_with("Expected the text \"0x_\" to be refused")
      }),
      it("refuses the text \"0x1__2\" as no number", fn() {
        // Act
        let actual_value =
          "0x1__2"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"0x1__2\" is not a numeric value")
        |> or_fail_with("Expected the text \"0x1__2\" to be refused")
      }),
      it("refuses the text \"0x1_\" as no number", fn() {
        // Act
        let actual_value =
          "0x1_"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"0x1_\" is not a numeric value")
        |> or_fail_with("Expected the text \"0x1_\" to be refused")
      }),
      it("refuses the text \"0b2\" as no number", fn() {
        // Act
        let actual_value =
          "0b2"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"0b2\" is not a numeric value")
        |> or_fail_with("Expected the text \"0b2\" to be refused")
      }),
      it("refuses the text \"0o8\" as no number", fn() {
        // Act
        let actual_value =
          "0o8"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"0o8\" is not a numeric value")
        |> or_fail_with("Expected the text \"0o8\" to be refused")
      }),
      it("refuses the text \"0x1G\" as no number", fn() {
        // Act
        let actual_value =
          "0x1G"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"0x1G\" is not a numeric value")
        |> or_fail_with("Expected the text \"0x1G\" to be refused")
      }),
      it("refuses the text \"0x1.5\" as no number", fn() {
        // Act
        let actual_value =
          "0x1.5"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"0x1.5\" is not a numeric value")
        |> or_fail_with("Expected the text \"0x1.5\" to be refused")
      }),
      it("refuses the text \"-0b\" as no number", fn() {
        // Act
        let actual_value =
          "-0b"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"-0b\" is not a numeric value")
        |> or_fail_with("Expected the text \"-0b\" to be refused")
      }),
      it("refuses the text \"١\" as no number", fn() {
        // Act
        let actual_value =
          "١"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"١\" is not a numeric value")
        |> or_fail_with("Expected the text \"١\" to be refused")
      }),
      it("refuses the text \"1\\u{00A0}\" as no number", fn() {
        // Act
        let actual_value =
          "1\u{00A0}"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"1\u{00A0}\" is not a numeric value")
        |> or_fail_with("Expected the text \"1\\u{00A0}\" to be refused")
      }),
      it("refuses the text \"1e131072\" as out of range", fn() {
        // Act
        let actual_value =
          "1e131072"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"1e131072\" is out of range for numeric")
        |> or_fail_with("Expected the text \"1e131072\" to be refused")
      }),
      it("refuses the text \"-1e131072\" as out of range", fn() {
        // Act
        let actual_value =
          "-1e131072"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"-1e131072\" is out of range for numeric")
        |> or_fail_with("Expected the text \"-1e131072\" to be refused")
      }),
      it("refuses the text \"1e-16384\" as out of range", fn() {
        // Act
        let actual_value =
          "1e-16384"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"1e-16384\" is out of range for numeric")
        |> or_fail_with("Expected the text \"1e-16384\" to be refused")
      }),
      it("refuses the text \"0e-16384\" as out of range", fn() {
        // Act
        let actual_value =
          "0e-16384"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"0e-16384\" is out of range for numeric")
        |> or_fail_with("Expected the text \"0e-16384\" to be refused")
      }),
      it("refuses the text \"0.1e-16383\" as out of range", fn() {
        // Act
        let actual_value =
          "0.1e-16383"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"0.1e-16383\" is out of range for numeric")
        |> or_fail_with("Expected the text \"0.1e-16383\" to be refused")
      }),
      it("refuses the text \"1e1073741823\" as out of range", fn() {
        // Act
        let actual_value =
          "1e1073741823"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"1e1073741823\" is out of range for numeric")
        |> or_fail_with("Expected the text \"1e1073741823\" to be refused")
      }),
      it("refuses the text \"1e1073741824\" as out of range", fn() {
        // Act
        let actual_value =
          "1e1073741824"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"1e1073741824\" is out of range for numeric")
        |> or_fail_with("Expected the text \"1e1073741824\" to be refused")
      }),
      it("refuses the text \"1e99999999999x\" as out of range", fn() {
        // Act
        let actual_value =
          "1e99999999999x"
          |> should
          |> encode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal("\"1e99999999999x\" is out of range for numeric")
        |> or_fail_with("Expected the text \"1e99999999999x\" to be refused")
      }),
      it(
        "refuses a hexadecimal integer of more than 131072 decimal digits",
        fn() {
          // Arrange
          let huge_hexadecimal = "0x" <> repeat("F", 109_000)

          // Act
          let actual_value =
            huge_hexadecimal
            |> should
            |> encode_as(codec.numeric, type_catalog.numeric())

          // Assert
          actual_value
          |> be_error()
          |> be_repeated_text(
            prefix: "\"0x",
            character: "F",
            count: 109_000,
            suffix: "\" is out of range for numeric",
          )
          |> or_fail_with(
            "Expected a hexadecimal integer of 109000 digits to be out of range",
          )
        },
      ),
    ]),
    group("refusing bytes", [
      it("refuses NULL", fn() {
        // Arrange
        let cell = Null

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal(UnexpectedNull(1, "value"))
        |> or_fail_with("Expected NullValue for NULL")
      }),
      it("refuses a header cut short", fn() {
        // Arrange
        let cell = Binary(<<0:16, 0:16, 0:16>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal(DecodeFailed(1, "value", "a numeric value is cut short"))
        |> or_fail_with("Expected a header of six bytes to be cut short")
      }),
      it("refuses digits cut short", fn() {
        // Arrange
        let cell = Binary(<<2:16, 0:16, 0:16, 0:16, 1:16>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal(DecodeFailed(1, "value", "a numeric value is cut short"))
        |> or_fail_with("Expected one digit of two to be cut short")
      }),
      it("refuses bytes after the digits", fn() {
        // Arrange
        let cell = Binary(<<1:16, 0:16, 0:16, 0:16, 1:16, 0>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal(DecodeFailed(
          1,
          "value",
          "a numeric value has bytes after its digits",
        ))
        |> or_fail_with("Expected a byte after the digits to be refused")
      }),
      it("refuses an unknown sign", fn() {
        // Arrange
        let cell = Binary(<<0:16, 0:16, 0x1234:16, 0:16>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal(DecodeFailed(1, "value", "0x1234 is not a numeric sign"))
        |> or_fail_with("Expected the sign 0x1234 to be refused")
      }),
      it("refuses a display scale above 16383", fn() {
        // Arrange
        let cell = Binary(<<0:16, 0:16, 0:16, 0x4000:16>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal(DecodeFailed(
          1,
          "value",
          "the display scale 16384 is too large",
        ))
        |> or_fail_with("Expected the display scale 16384 to be refused")
      }),
      it("refuses a digit of 10000", fn() {
        // Arrange
        let cell = Binary(<<1:16, 0:16, 0:16, 0:16, 10_000:16>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal(DecodeFailed(
          1,
          "value",
          "the numeric digit 10000 is not below 10000",
        ))
        |> or_fail_with("Expected the digit 10000 to be refused")
      }),
      it("refuses a negative digit", fn() {
        // Arrange
        let cell = Binary(<<1:16, 0:16, 0:16, 0:16, 0xFFFF:16>>)

        // Act
        let actual_value =
          cell
          |> should
          |> decode_as(codec.numeric, type_catalog.numeric())

        // Assert
        actual_value
        |> be_error()
        |> be_equal(DecodeFailed(
          1,
          "value",
          "the numeric digit 65535 is not below 10000",
        ))
        |> or_fail_with("Expected the digit 65535 to be refused")
      }),
    ]),
  ])
}
