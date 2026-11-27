//// Describes each distinct statement of the fixture files on the bench
//// server: a Describe gives the parameter type OIDs, and the driver's
//// catalog says what each OID is.

import bench/fixture.{type FixtureFile}
import bench/parameter_type.{
  type ParameterType, ArrayParameter, ArrayType, ScalarParameter,
  UnsupportedParameter, classify,
}
import bench/workload.{
  type SkipReason, DescribeFailed, StatementRefused, UnsupportedType,
}
import bench/workload_maker.{
  type StatementShape, Described, NotDescribed, is_reset,
}
import dream_postgres/driver/catalog.{type Catalog, describe_underlying}
import dream_postgres/driver/connection.{
  type Connection, type PrepareError, PrepareFailed, PrepareNotConnected,
  PrepareRefused, PrepareUnencodable, prepare, statement,
}
import dream_postgres/internal/cell.{type ParameterDescription}
import gleam/dict.{type Dict, from_list}
import gleam/list.{filter, flat_map, map, try_map, unique}
import gleam/result.{map as map_ok, map_error, try}
import gleam/string.{inspect}

/// The distinct statements of the fixture files, in the order they first
/// appear, without the resets.
///
/// ## Parameters
///
/// - `fixtures`: the fixture files
///
/// ## Returns
///
/// Each distinct SQL text once.
pub fn distinct_statements(fixtures: List(FixtureFile)) -> List(String) {
  fixtures
  |> flat_map(fn(fixture) { map(fixture.queries, fn(query) { query.sql }) })
  |> unique
  |> filter(fn(sql) { !is_reset(sql) })
}

/// Describes each statement on the server.
///
/// ## Parameters
///
/// - `connection`: a connection to the bench server, with the schema
/// - `catalog`: a type catalog
/// - `statements`: the distinct statements
/// - `deadline_milliseconds`: the longest time for each request
///
/// ## Returns
///
/// The shape of each statement, by its SQL.
pub fn describe_statements(
  connection: Connection,
  catalog: Catalog,
  statements: List(String),
  deadline_milliseconds: Int,
) -> Dict(String, StatementShape) {
  statements
  |> map(fn(sql) {
    #(sql, describe_statement(connection, catalog, sql, deadline_milliseconds))
  })
  |> from_list
}

fn describe_statement(
  connection: Connection,
  catalog: Catalog,
  sql: String,
  deadline_milliseconds: Int,
) -> StatementShape {
  let parameter_types = {
    use description <- try(
      prepare(connection, statement(sql), deadline_milliseconds)
      |> map_error(prepare_skip_reason),
    )
    try_map(description.parameters, fn(parameter) {
      parameter_type(connection, catalog, parameter, deadline_milliseconds)
    })
  }
  case parameter_types {
    Ok(types) -> Described(types)
    Error(reason) -> NotDescribed(reason)
  }
}

fn prepare_skip_reason(error: PrepareError) -> SkipReason {
  case error {
    PrepareRefused(report:, ..) -> StatementRefused(report.code, report.message)
    PrepareFailed(..) | PrepareNotConnected(..) | PrepareUnencodable(..) ->
      DescribeFailed(inspect(error))
  }
}

fn parameter_type(
  connection: Connection,
  catalog: Catalog,
  parameter: ParameterDescription,
  deadline_milliseconds: Int,
) -> Result(ParameterType, SkipReason) {
  type_of_id(connection, catalog, parameter.type_id, deadline_milliseconds)
}

fn type_of_id(
  connection: Connection,
  catalog: Catalog,
  type_id: Int,
  deadline_milliseconds: Int,
) -> Result(ParameterType, SkipReason) {
  use description <- try(
    describe_underlying(catalog, connection, type_id, deadline_milliseconds)
    |> map_error(fn(error) { DescribeFailed(inspect(error)) }),
  )
  case classify(description) {
    ScalarParameter(parameter_type:) -> Ok(parameter_type)
    UnsupportedParameter(type_name:) -> Error(UnsupportedType(type_name))
    ArrayParameter(element_type_id:) ->
      type_of_id(connection, catalog, element_type_id, deadline_milliseconds)
      |> map_ok(ArrayType)
  }
}
