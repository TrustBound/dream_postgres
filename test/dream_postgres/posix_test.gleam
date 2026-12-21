//// The Posix type lists exactly the errno names of OTP 28 and OTP 29, from
//// the copies of their lists in test/fixtures/otp, less "unknown" (the name
//// for an errno that OTP 28 does not know) and "esuccess" (success, not an
//// error).

import dream_postgres/posix.{
  Econnrefused, NotAnAtom, Unlisted, get_codes, get_name, reason_to_posix,
}
import dream_test/matchers.{
  be_equal, be_error, be_ok, be_true, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/atom.{from_name}
import fixtures/otp_errno_names.{sorted}
import gleam/dynamic.{int}
import gleam/list.{all, map, sort}
import gleam/string.{compare}
import snippets/posix_name.{format_os_reason}

pub fn tests() -> TestSuite {
  describe("posix", [
    it("the name of a refused connection", fn() {
      // Act
      let value = format_os_reason(from_name("econnrefused"))

      // Assert
      value
      |> should
      |> be_equal(Ok(#("econnrefused", True)))
      |> or_fail_with("Expected the name of a refused connection")
    }),
    it("lists exactly the names of OTP 28 and OTP 29", fn() {
      // Arrange
      let otp_names = sorted()

      // Act
      let listed =
        get_codes()
        |> map(get_name)
        |> sort(compare)

      // Assert
      listed
      |> should
      |> be_equal(otp_names)
      |> or_fail_with("Expected the names of OTP 28 and 29")
    }),
    it("gives each listed name its own variant", fn() {
      // Act
      let round_trips =
        all(get_codes(), fn(code) {
          reason_to_posix(from_name(get_name(code))) == Ok(code)
        })

      // Assert
      round_trips
      |> should
      |> be_true()
      |> or_fail_with("Expected every name to give its own variant")
    }),
    it("reads econnrefused as Econnrefused", fn() {
      // Arrange
      let reason = from_name("econnrefused")

      // Act
      let code = reason_to_posix(reason)

      // Assert
      code
      |> should
      |> be_ok()
      |> be_equal(Econnrefused)
      |> or_fail_with("Expected Econnrefused")
    }),
    it("reads a name that no list has as Unlisted", fn() {
      // Arrange
      let reason = from_name("errno_999")

      // Act
      let code = reason_to_posix(reason)

      // Assert
      code
      |> should
      |> be_ok()
      |> be_equal(Unlisted("errno_999"))
      |> or_fail_with("Expected Unlisted(\"errno_999\")")
    }),
    it("refuses a reason that is not an atom", fn() {
      // Arrange
      let reason = int(7)

      // Act
      let code = reason_to_posix(reason)

      // Assert
      code
      |> should
      |> be_error()
      |> be_equal(NotAnAtom(reason))
      |> or_fail_with("Expected NotAnAtom for the integer 7")
    }),
    it("names an Unlisted value by the name it holds", fn() {
      // Act
      let name = get_name(Unlisted("errno_999"))

      // Assert
      name
      |> should
      |> be_equal("errno_999")
      |> or_fail_with("Expected errno_999")
    }),
  ])
}
