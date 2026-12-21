//// Test catalog concurrency using SQL traffic and public results. Both
//// members belong to one pool. The first statement waits at a wire gate.

import dream_postgres/raw.{Base, Composite, Enum, TypeDescription}
import dream_test/context.{setup}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite, group}
import dream_test/unit
import dream_test/unit_context.{describe, it}
import fixtures/catalog_race.{
  type Race, Absent, BuiltIns, Found, Integer, Missing, Place, StringValue,
  UserType, Weather, absent_id, after_disconnect, read_loads, run_race,
}

const number = Found(TypeDescription(23, "pg_catalog", "int4", Base))

const text_type = Found(TypeDescription(25, "pg_catalog", "text", Base))

/// Require concurrent replies and exact load order.
pub fn tests() -> TestSuite {
  group("the shared catalog on two sessions", [
    simultaneous_builtins(),
    private_types(),
    during_load(),
    cached_type(),
    unit.describe("a dropped database connection", [
      unit.it("leaves the other member usable after a user lookup", fn() {
        // Act
        let result = after_disconnect()
        // Assert
        result
        |> should
        |> be_equal(Ok(number))
        |> or_fail_with("Expected int4 on the remaining session")
      }),
      unit.it(
        "loads exactly once for each miss and never for a known type",
        fn() {
          // Act
          let result = read_loads()
          // Assert
          result
          |> should
          |> be_equal(Ok(#(Missing(absent_id), [BuiltIns, UserType])))
          |> or_fail_with(
            "Expected one shared load and one unsuccessful user lookup",
          )
        },
      ),
    ]),
  ])
}

fn setup_race(warm, first, second) {
  setup(fn() { run_race(warm, first, second) }, teardown: fn(_outcome) {
    Ok(Nil)
  })
}

fn read_kind(result) {
  case result {
    Found(description) -> Ok(description.kind)
    Missing(id) -> Error(id)
  }
}

fn simultaneous_builtins() {
  describe(
    "an older built-in load completes last",
    setup_race(False, Integer, StringValue),
    [
      it(
        "returns the newer answer before releasing the first call",
        fn(race: Race) {
          // Act
          let observed = race.second
          // Assert
          observed
          |> should
          |> be_equal(text_type)
          |> or_fail_with(
            "Expected the pool to return the type for its own session",
          )
        },
      ),
      it("finishes the original read from the shared table", fn(race: Race) {
        // Act
        let observed = race.first
        // Assert
        observed
        |> should
        |> be_equal(number)
        |> or_fail_with(
          "Expected the pool to return the type for its own session",
        )
      }),
      it("issues both independent requests", fn(race: Race) {
        // Act
        let observed = race.during
        // Assert
        observed
        |> should
        |> be_equal([BuiltIns, BuiltIns])
        |> or_fail_with("Expected the pool to preserve the catalog load order")
      }),
    ],
  )
}

fn private_types() {
  describe(
    "two uncommitted type definitions",
    setup_race(False, Weather, Place),
    [
      it("retains the enum of the waiting session", fn(race: Race) {
        // Act
        let observed = read_kind(race.first)
        // Assert
        observed
        |> should
        |> be_equal(Ok(Enum(["sunny", "rainy"])))
        |> or_fail_with(
          "Expected the pool to return the type for its own session",
        )
      }),
      it("returns fields visible only in the other transaction", fn(race: Race) {
        // Act
        let observed = read_kind(race.second)
        // Assert
        observed
        |> should
        |> be_equal(Ok(Composite([#("street", 25), #("number", 23)])))
        |> or_fail_with(
          "Expected the pool to return the type for its own session",
        )
      }),
    ],
  )
}

fn during_load() {
  describe(
    "a lookup during a built-in load",
    setup_race(False, Integer, Weather),
    [
      it(
        "loads the other member’s new type while the first query waits",
        fn(race: Race) {
          // Act
          let observed = read_kind(race.second)
          // Assert
          observed
          |> should
          |> be_equal(Ok(Enum(["sunny", "rainy"])))
          |> or_fail_with(
            "Expected the pool to return the type for its own session",
          )
        },
      ),
      it("starts the built-in query first", fn(race: Race) {
        // Act
        let observed = race.blocked
        // Assert
        observed
        |> should
        |> be_equal([BuiltIns])
        |> or_fail_with("Expected the pool to hold the requested catalog query")
      }),
      it("starts only the user query after the first request", fn(race: Race) {
        // Act
        let observed = race.during
        // Assert
        observed
        |> should
        |> be_equal([BuiltIns, UserType])
        |> or_fail_with("Expected the pool to preserve the catalog load order")
      }),
      it("returns the released result", fn(race: Race) {
        // Act
        let observed = race.first
        // Assert
        observed
        |> should
        |> be_equal(number)
        |> or_fail_with(
          "Expected the pool to return the type for its own session",
        )
      }),
    ],
  )
}

fn cached_type() {
  describe(
    "a known type during a user lookup",
    setup_race(True, Absent, StringValue),
    [
      it("returns text from the shared table", fn(race: Race) {
        // Act
        let observed = race.second
        // Assert
        observed
        |> should
        |> be_equal(text_type)
        |> or_fail_with(
          "Expected the pool to return the type for its own session",
        )
      }),
      it("first reads the built-ins", fn(race: Race) {
        // Act
        let observed = race.before
        // Assert
        observed
        |> should
        |> be_equal([BuiltIns])
        |> or_fail_with("Expected the pool to warm the catalog once")
      }),
      it("sends the user lookup next", fn(race: Race) {
        // Act
        let observed = race.blocked
        // Assert
        observed
        |> should
        |> be_equal([BuiltIns, UserType])
        |> or_fail_with("Expected the pool to hold the requested catalog query")
      }),
      it("performs no new load for text", fn(race: Race) {
        // Act
        let observed = race.during
        // Assert
        observed
        |> should
        |> be_equal(race.blocked)
        |> or_fail_with("Expected the pool to preserve the catalog load order")
      }),
      it("reports the missing OID after release", fn(race: Race) {
        // Act
        let observed = race.first
        // Assert
        observed
        |> should
        |> be_equal(Missing(absent_id))
        |> or_fail_with(
          "Expected the pool to return the type for its own session",
        )
      }),
    ],
  )
}
