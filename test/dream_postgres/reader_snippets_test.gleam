//// Tests of the examples in the docs of the functions that read a value.

import dream_postgres/codec.{int, text}
import dream_postgres/config.{default_config}
import dream_postgres/error
import dream_postgres/network.{Ipv4, Ipv6}
import dream_postgres/query.{named, parameter, query}
import dream_postgres/sql_state.{UniqueViolation, parse_sql_state}
import dream_postgres/table.{table, table_in_schema}
import dream_postgres/vector.{
  dict_to_sparse_vector, list_to_half_vector, list_to_vector,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit
import fixtures/postgres_failure
import fixtures/reader_failures.{missing_column_failure, unique_email_failure}
import gleam/dict
import snippets/audit_table_name.{format_audit_table}
import snippets/codec_name_label.{get_optional_text_name}
import snippets/condition_label.{format_condition}
import snippets/constraint_class.{is_constraint_failure}
import snippets/email_constraint.{is_email_key_violated}
import snippets/failed_table.{format_failed_table}
import snippets/half_vector_size.{is_half_embedding_size}
import snippets/qualified_table_name.{format_qualified_name}
import snippets/query_label.{format_query_label}
import snippets/query_parameter_count.{get_parameter_count}
import snippets/query_sql_line.{format_sql_line}
import snippets/server_message.{format_server_message}
import snippets/single_host.{is_single_host}
import snippets/sparse_vector_size.{is_vocabulary_size}
import snippets/target_line.{format_target}
import snippets/vector_size.{is_embedding_size}

pub fn tests() -> TestSuite {
  unit.describe("the examples of the readers", [
    unit.group("reading a codec", [
      unit.it("names an optional text codec as errors name it", fn() {
        // Act
        let found = get_optional_text_name()

        // Assert
        found
        |> should
        |> be_equal("nullable text")
        |> or_fail_with("Expected the name of an optional text codec")
      }),
    ]),
    unit.group("reading a config", [
      unit.it("gives the host and the port of a config for a log line", fn() {
        // Arrange
        let config = default_config()

        // Act
        let found = format_target(config)

        // Assert
        found
        |> should
        |> be_equal("localhost:5432")
        |> or_fail_with("Expected localhost:5432")
      }),
    ]),
    unit.group("reading a network", [
      unit.it("sees one host in an IPv4 network of 32 bits", fn() {
        // Arrange
        let address = Ipv4(192, 168, 1, 10)

        // Act
        let found = is_single_host(address, 32)

        // Assert
        found
        |> should
        |> be_equal(True)
        |> or_fail_with("Expected one host")
      }),
      unit.it("sees more than one host in an IPv4 network of 24 bits", fn() {
        // Arrange
        let address = Ipv4(192, 168, 1, 0)

        // Act
        let found = is_single_host(address, 24)

        // Assert
        found
        |> should
        |> be_equal(False)
        |> or_fail_with("Expected more than one host")
      }),
      unit.it("sees one host in an IPv6 network of 128 bits", fn() {
        // Arrange
        let address = Ipv6(0, 0, 0, 0, 0, 0, 0, 1)

        // Act
        let found = is_single_host(address, 128)

        // Assert
        found
        |> should
        |> be_equal(True)
        |> or_fail_with("Expected one IPv6 host")
      }),
    ]),
    unit.group("reading a query", [
      unit.it("gives the SQL of a query for a log line", fn() {
        // Arrange
        let subject = query("SELECT 1")

        // Act
        let found = format_sql_line(subject)

        // Assert
        found
        |> should
        |> be_equal("sql: SELECT 1")
        |> or_fail_with("Expected the SQL in the log line")
      }),
      unit.it("gives the name of a named query", fn() {
        // Arrange
        let subject = query("SELECT 1") |> named("user.find")

        // Act
        let found = format_query_label(subject)

        // Assert
        found
        |> should
        |> be_equal("user.find")
        |> or_fail_with("Expected the name of the query")
      }),
      unit.it("gives a label for a query with no name", fn() {
        // Arrange
        let subject = query("SELECT 1")

        // Act
        let found = format_query_label(subject)

        // Assert
        found
        |> should
        |> be_equal("unnamed")
        |> or_fail_with("Expected the label of a query with no name")
      }),
      unit.it("counts the parameters of a query", fn() {
        // Arrange
        let subject =
          query("SELECT $1, $2")
          |> parameter(int, 1)
          |> parameter(text, "a")

        // Act
        let found = get_parameter_count(subject)

        // Assert
        found
        |> should
        |> be_equal(2)
        |> or_fail_with("Expected two parameters")
      }),
      unit.it("counts no parameter for a query with none", fn() {
        // Arrange
        let subject = query("SELECT 1")

        // Act
        let found = get_parameter_count(subject)

        // Assert
        found
        |> should
        |> be_equal(0)
        |> or_fail_with("Expected no parameter")
      }),
    ]),
    unit.group("reading a SQLSTATE", [
      unit.it("names a listed condition", fn() {
        // Arrange
        let state = UniqueViolation

        // Act
        let found = format_condition(state)

        // Assert
        found
        |> should
        |> be_equal("unique_violation")
        |> or_fail_with("Expected the condition name")
      }),
      unit.it("gives the code of an unlisted condition", fn() {
        // Arrange
        let state = parse_sql_state("ZZ999")

        // Act
        let found = format_condition(state)

        // Assert
        found
        |> should
        |> be_equal("unlisted ZZ999")
        |> or_fail_with("Expected the unlisted code")
      }),
      unit.it("sees a refused constraint in a unique violation", fn() {
        // Arrange
        let state = UniqueViolation

        // Act
        let found = is_constraint_failure(state)

        // Assert
        found
        |> should
        |> be_equal(True)
        |> or_fail_with("Expected a constraint failure")
      }),
      unit.it("sees no refused constraint in a serialization failure", fn() {
        // Arrange
        let state = parse_sql_state("40001")

        // Act
        let found = is_constraint_failure(state)

        // Assert
        found
        |> should
        |> be_equal(False)
        |> or_fail_with("Expected no constraint failure")
      }),
    ]),
    unit.group("reading a table", [
      unit.it("names the audit table of a table in a schema", fn() {
        // Arrange
        let subject = table_in_schema("billing", "invoices")

        // Act
        let found = format_audit_table(subject)

        // Assert
        found
        |> should
        |> be_equal("audit_invoices")
        |> or_fail_with("Expected the audit table name")
      }),
      unit.it("gives the schema and the name of a table in a schema", fn() {
        // Arrange
        let subject = table_in_schema("billing", "invoices")

        // Act
        let found = format_qualified_name(subject)

        // Assert
        found
        |> should
        |> be_equal("billing.invoices")
        |> or_fail_with("Expected the schema and the name")
      }),
      unit.it("gives only the name of a table from the search path", fn() {
        // Arrange
        let subject = table("users")

        // Act
        let found = format_qualified_name(subject)

        // Assert
        found
        |> should
        |> be_equal("users")
        |> or_fail_with("Expected only the name")
      }),
    ]),
    unit.group("reading a vector", [
      unit.it("sees the size of a vector", fn() {
        // Arrange
        let assert Ok(subject) = list_to_vector([1.0, 2.0, 3.0])

        // Act
        let found = is_embedding_size(subject, 3)

        // Assert
        found
        |> should
        |> be_equal(True)
        |> or_fail_with("Expected three dimensions")
      }),
      unit.it("sees a vector of another size", fn() {
        // Arrange
        let assert Ok(subject) = list_to_vector([1.0, 2.0, 3.0])

        // Act
        let found = is_embedding_size(subject, 4)

        // Assert
        found
        |> should
        |> be_equal(False)
        |> or_fail_with("Expected not four dimensions")
      }),
      unit.it("sees the size of a half vector", fn() {
        // Arrange
        let assert Ok(subject) = list_to_half_vector([1.0, 2.0])

        // Act
        let found = is_half_embedding_size(subject, 2)

        // Assert
        found
        |> should
        |> be_equal(True)
        |> or_fail_with("Expected two dimensions")
      }),
      unit.it("sees the size of a sparse vector", fn() {
        // Arrange
        let assert Ok(subject) =
          dict_to_sparse_vector(5, dict.from_list([#(0, 1.0)]))

        // Act
        let found = is_vocabulary_size(subject, 5)

        // Assert
        found
        |> should
        |> be_equal(True)
        |> or_fail_with("Expected five dimensions")
      }),
    ]),
    unit.group("reading a failure", [
      unit.it("gives the message of the server", fn() {
        // Arrange
        let failure = unique_email_failure()

        // Act
        let found = format_server_message(failure)

        // Assert
        found
        |> should
        |> be_equal("the message")
        |> or_fail_with("Expected the message of the server")
      }),
      unit.it("says that the server sent no report for a missing row", fn() {
        // Arrange
        let failure = postgres_failure.without_query(error.NoRows)

        // Act
        let found = format_server_message(failure)

        // Assert
        found
        |> should
        |> be_equal("the server sent no error report")
        |> or_fail_with("Expected no report")
      }),
      unit.it("sees the email key in a unique violation", fn() {
        // Arrange
        let failure = unique_email_failure()

        // Act
        let found = is_email_key_violated(failure)

        // Assert
        found
        |> should
        |> be_equal(True)
        |> or_fail_with("Expected the email key")
      }),
      unit.it("sees no email key for a missing row", fn() {
        // Arrange
        let failure = postgres_failure.without_query(error.NoRows)

        // Act
        let found = is_email_key_violated(failure)

        // Assert
        found
        |> should
        |> be_equal(False)
        |> or_fail_with("Expected no email key")
      }),
      unit.it("gives the table that a failure names", fn() {
        // Arrange
        let failure = missing_column_failure()

        // Act
        let found = format_failed_table(failure)

        // Assert
        found
        |> should
        |> be_equal("users")
        |> or_fail_with("Expected the table users")
      }),
      unit.it("gives a note when a failure names no table", fn() {
        // Arrange
        let failure = postgres_failure.without_query(error.NoRows)

        // Act
        let found = format_failed_table(failure)

        // Assert
        found
        |> should
        |> be_equal("no table")
        |> or_fail_with("Expected the note for no table")
      }),
    ]),
  ])
}
