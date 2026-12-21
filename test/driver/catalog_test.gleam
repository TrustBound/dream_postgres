//// Tests for `dream_postgres/internal/driver/catalog`, the type catalog, on the
//// driver servers of PostgreSQL 16 to 19.
////
//// Setup hooks start each catalog with its connection and stop both after
//// the test. The tests make their types in a transaction, in a schema
//// whose name no other test uses, and the teardown rolls it back, so no
//// type stays on the server and other tests never see them. A load that
//// must stay open waits behind an advisory lock of a control connection,
//// with a key that no other test uses, so no test sleeps. The tests of a
//// lock wait share one act, so the wait happens once.

import dream_postgres/internal/driver/catalog.{
  type CatalogError, type CatalogEvent, CatalogProcessDown, LoadStarted,
  UnknownType, load_underlying_type, supervised,
}
import dream_postgres/internal/driver/connection.{stop}
import dream_postgres/internal/driver/connection/extended_query.{run}
import dream_postgres/internal/driver/connection/statement.{statement}
import dream_postgres/internal/driver/deadline.{Within}
import dream_postgres/raw.{
  type TypeDescription, Array, Base, Composite, Domain, Enum, Multirange, Pseudo,
  Range, TypeDescription,
}
import dream_test/context.{value}
import dream_test/matchers.{be_equal, be_error, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit_context.{after_each, before_each, describe, group, it}
import driver/server_catalog.{
  type CatalogSession, type LoadRace, type RaceOutcome, begin_in_schema,
  begin_with_types, block_connection, catalog_session_setup,
  describe_in_new_catalog, find_part_type, find_type, load_found_type, load_type,
  load_unknown_type, next_catalog_event, on_session_connection, race_act_setup,
  received_catalog_events, start_test_catalog, start_test_watched_catalog,
  stop_catalog_session, type_oid, unblock_connection,
}
import driver/server_connection.{
  caller_answer, run_failing_statement, run_setup_simple_query, start_caller,
  start_in_ended_owner,
}
import driver/servers.{type Server, driver_servers, first_driver_server}
import gleam/int.{to_string}
import gleam/list.{flatten, map}
import gleam/option.{None}
import gleam/otp/static_supervisor.{OneForOne, add, new, start}
import gleam/result.{map_error, try}
import gleam/string.{inspect}
import matchers/extract_fixed_statement_refusal_code.{
  extract_fixed_statement_refusal_code,
}
import matchers/extract_load_failure.{extract_load_failure}
import matchers/extract_run_refusal_code.{extract_run_refusal_code}
import matchers/extract_type_kind.{extract_type_kind}

/// A type OID that no server of the tests has.
const unknown_type_id = 4_294_967_000

const int4 = TypeDescription(23, "pg_catalog", "int4", Base)

const text_type = TypeDescription(25, "pg_catalog", "text", Base)

const int4range = TypeDescription(3904, "pg_catalog", "int4range", Range(23))

/// A built-in type and its description.
type BuiltInTypeCase {
  BuiltInTypeCase(name: String, type_id: Int, expected: TypeDescription)
}

/// An extension type of the schema `public`, by its name.
type ExtensionTypeCase {
  ExtensionTypeCase(name: String, type_name: String)
}

const domain_chain_setup =
  "CREATE DOMAIN {schema}.inner_range AS int4range; "
  <> "CREATE DOMAIN {schema}.outer_range AS {schema}.inner_range"

// An older load of the built-in types that ends last ----------------------
//
// Load 1 of the built-in types waits on a blocked connection. A lookup of
// another built-in type on another connection runs load 2, which ends
// first. Load 1 ends last, so its table does not replace the table of
// load 2, and both answers come from the built-in types.

type OlderBuiltInLoad {
  OlderBuiltInLoad(
    during: Result(TypeDescription, CatalogError),
    waited: Result(TypeDescription, CatalogError),
  )
}

// A type of the caller's own transaction, while another connection loads --
//
// The blocked connection makes an enum in its open transaction, and its
// lookup waits behind a lock. Another connection makes a composite in its
// own open transaction and looks it up, and that load ends first. Then the
// waiting lookup runs. Each answer comes from its own connection's session,
// so the enum is found though the other load ended last-but-one.

type OwnTypeDuringOtherLoad {
  OwnTypeDuringOtherLoad(
    other_answer: Result(TypeDescription, CatalogError),
    own_answer: Result(TypeDescription, CatalogError),
  )
}

// A lookup during a load: one act for four tests -------------------------------
//
// Load 1 waits on a blocked connection. A lookup on another connection, of
// a type that its transaction made after load 1 started, loads again at
// once, while load 1 still waits. Load 1 ends after load 2, so its older
// table does not replace the table of load 2.

type DuringLoad {
  DuringLoad(
    first_event: Result(CatalogEvent, Nil),
    during: Result(TypeDescription, CatalogError),
    later_events: List(CatalogEvent),
    first_answer: Result(TypeDescription, CatalogError),
  )
}

// A known type during a load: one act for five tests ---------------------------
//
// While load 2 waits on a blocked connection, a lookup of a type of load 1
// is answered from load 1, with no load of its own.

type KnownDuringLoad {
  KnownDuringLoad(
    first_events: List(CatalogEvent),
    second_event: Result(CatalogEvent, Nil),
    text: Result(TypeDescription, CatalogError),
    events_during: List(CatalogEvent),
    waiting_answer: Result(TypeDescription, CatalogError),
  )
}

/// The tests of the type catalog. The describes run one after the other;
/// the tests of one group run at the same time.
pub fn tests() -> TestSuite {
  suite.group("dream_postgres/internal/driver/catalog", [
    session_tests(),
    lookup_during_load_tests(),
    own_type_during_other_load_tests(),
    older_built_in_load_tests(),
    ended_connection_tests(),
    known_type_during_load_tests(),
    supervisor_tests(),
  ])
}

// With a catalog of its own ---------------------------------------------------

fn session_tests() -> TestSuite {
  describe(
    "with a catalog of its own",
    catalog_session_setup(first_driver_server),
    [
      after_each(stop_catalog_session),
      group("on each driver server", map(driver_servers(), server_tests)),
      group("loads", load_tests()),
      group("the loads it tells of", watched_load_tests()),
      group("failed loads", failed_load_tests()),
      group("the process", process_tests()),
    ],
  )
}

fn server_tests(server: Server) {
  group(
    "PostgreSQL " <> to_string(server.version),
    flatten([
      [before_each(start_test_catalog(server))],
      map(built_in_type_cases(), built_in_type_test),
      map(extension_type_cases(), extension_type_test),
      new_type_tests(),
      domain_tests(),
    ]),
  )
}

fn built_in_type_cases() -> List(BuiltInTypeCase) {
  [
    BuiltInTypeCase(
      "describes a base type, an array, a range, a multirange and a pseudo-type",
      23,
      int4,
    ),
    BuiltInTypeCase(
      "describes an array",
      1007,
      TypeDescription(1007, "pg_catalog", "_int4", Array(23)),
    ),
    BuiltInTypeCase("describes a range", 3904, int4range),
    BuiltInTypeCase(
      "describes a multirange",
      4451,
      TypeDescription(4451, "pg_catalog", "int4multirange", Multirange(3904)),
    ),
    BuiltInTypeCase(
      "describes a pseudo-type",
      2278,
      TypeDescription(2278, "pg_catalog", "void", Pseudo),
    ),
  ]
}

fn built_in_type_test(test_case: BuiltInTypeCase) {
  it(test_case.name, fn(session: CatalogSession) {
    // Act
    let description =
      catalog.describe(
        session.catalog,
        test_case.type_id,
        Within(5000),
        session.connection,
      )

    // Assert
    description
    |> should
    |> be_ok
    |> be_equal(test_case.expected)
    |> or_fail_with("Expected the description of the built-in type")
  })
}

fn extension_type_cases() -> List(ExtensionTypeCase) {
  [
    ExtensionTypeCase(
      "describes the extension types hstore, ltree and vector",
      "hstore",
    ),
    ExtensionTypeCase("describes the extension type ltree", "ltree"),
    ExtensionTypeCase("describes the extension type vector", "vector"),
  ]
}

fn extension_type_test(test_case: ExtensionTypeCase) {
  group("the extension type " <> test_case.type_name, [
    before_each(find_type(test_case.type_name)),
    it(test_case.name, fn(session: CatalogSession) {
      // Act
      let description =
        catalog.describe(
          session.catalog,
          session.type_id,
          Within(5000),
          session.connection,
        )

      // Assert
      description
      |> should
      |> be_ok
      |> be_equal(TypeDescription(
        session.type_id,
        "public",
        test_case.type_name,
        Base,
      ))
      |> or_fail_with(
        "Expected " <> test_case.type_name <> " as a base type of public",
      )
    }),
  ])
}

fn new_type_tests() {
  [
    group("an enum", [
      before_each(begin_with_types(
        "CREATE TYPE {schema}.mood AS ENUM ('sad', 'happy'); "
        <> "ALTER TYPE {schema}.mood ADD VALUE 'calm' BEFORE 'happy'",
      )),
      before_each(find_type("{schema}.mood")),
      it(
        "describes an enum outside the search_path with its labels in order",
        fn(session: CatalogSession) {
          // Act
          let description =
            catalog.describe(
              session.catalog,
              session.type_id,
              Within(5000),
              session.connection,
            )

          // Assert
          description
          |> should
          |> be_ok
          |> be_equal(TypeDescription(
            session.type_id,
            session.schema,
            "mood",
            Enum(["sad", "calm", "happy"]),
          ))
          |> or_fail_with(
            "Expected the enum of its schema with sad, calm, happy",
          )
        },
      ),
    ]),
    group("a composite", [
      before_each(begin_with_types(
        "CREATE TYPE {schema}.trio AS (a int4, b text, c bool); "
        <> "ALTER TYPE {schema}.trio DROP ATTRIBUTE b",
      )),
      before_each(find_type("{schema}.trio")),
      it(
        "describes a composite with its fields, without a dropped one",
        fn(session: CatalogSession) {
          // Act
          let description =
            catalog.describe(
              session.catalog,
              session.type_id,
              Within(5000),
              session.connection,
            )

          // Assert
          description
          |> should
          |> be_ok
          |> be_equal(TypeDescription(
            session.type_id,
            session.schema,
            "trio",
            Composite([#("a", 23), #("c", 16)]),
          ))
          |> or_fail_with("Expected the composite with the fields a and c")
        },
      ),
    ]),
  ]
}

fn domain_tests() {
  [
    group("a domain over a domain", [
      before_each(begin_with_types(domain_chain_setup)),
      before_each(find_type("{schema}.outer_range")),
      before_each(find_part_type("{schema}.inner_range")),
      it(
        "describes a domain over a domain as a domain over the inner one",
        fn(session: CatalogSession) {
          // Act
          let description =
            catalog.describe(
              session.catalog,
              session.type_id,
              Within(5000),
              session.connection,
            )

          // Assert
          description
          |> should
          |> be_ok
          |> be_equal(TypeDescription(
            session.type_id,
            session.schema,
            "outer_range",
            Domain(session.part_type_id),
          ))
          |> or_fail_with("Expected the outer domain over the inner one")
        },
      ),
      it(
        "follows a domain over a domain over a range to the range",
        fn(session: CatalogSession) {
          // Act
          let description =
            load_underlying_type(
              session.catalog,
              session.type_id,
              Within(5000),
              session.connection,
            )

          // Assert
          description
          |> should
          |> be_ok
          |> be_equal(int4range)
          |> or_fail_with("Expected int4range under the outer domain")
        },
      ),
    ]),
    group("a domain over a composite", [
      before_each(begin_with_types(
        "CREATE TYPE {schema}.pair AS (left_side int4, right_side text); "
        <> "CREATE DOMAIN {schema}.checked_pair AS {schema}.pair",
      )),
      before_each(find_type("{schema}.checked_pair")),
      before_each(find_part_type("{schema}.pair")),
      it(
        "follows a domain over a composite to the composite",
        fn(session: CatalogSession) {
          // Act
          let description =
            load_underlying_type(
              session.catalog,
              session.type_id,
              Within(5000),
              session.connection,
            )

          // Assert
          description
          |> should
          |> be_ok
          |> be_equal(TypeDescription(
            session.part_type_id,
            session.schema,
            "pair",
            Composite([#("left_side", 23), #("right_side", 25)]),
          ))
          |> or_fail_with("Expected the composite under the domain")
        },
      ),
    ]),
  ]
}

// Loads -----------------------------------------------------------------------

fn load_tests() {
  [
    before_each(start_test_catalog(first_driver_server)),
    group("after a load", [
      before_each(load_type(23)),
      it(
        "loads one time for an unknown type, then gives UnknownType",
        fn(session: CatalogSession) {
          // Act
          let unknown =
            catalog.describe(
              session.catalog,
              unknown_type_id,
              Within(5000),
              session.connection,
            )

          // Assert
          unknown
          |> should
          |> be_error
          |> be_equal(UnknownType(unknown_type_id))
          |> or_fail_with("Expected UnknownType after the second load")
        },
      ),
      group("and a new type", [
        before_each(begin_with_types(
          "CREATE TYPE {schema}.later AS ENUM ('one')",
        )),
        before_each(find_type("{schema}.later")),
        it(
          "finds a type that was made after the last load",
          fn(session: CatalogSession) {
            // Act
            let description =
              catalog.describe(
                session.catalog,
                session.type_id,
                Within(5000),
                session.connection,
              )

            // Assert
            description
            |> should
            |> be_ok
            |> extract_type_kind
            |> be_equal(Enum(["one"]))
            |> or_fail_with("Expected the new enum after a reload")
          },
        ),
      ]),
    ]),
    group("after a lookup of a user type on the same connection", [
      before_each(load_unknown_type(unknown_type_id)),
      before_each(begin_with_types(
        "CREATE TYPE {schema}.second AS ENUM ('two')",
      )),
      before_each(find_type("{schema}.second")),
      it(
        "finds a second user type on the same connection",
        fn(session: CatalogSession) {
          // Act
          let description =
            catalog.describe(
              session.catalog,
              session.type_id,
              Within(5000),
              session.connection,
            )

          // Assert
          description
          |> should
          |> be_ok
          |> extract_type_kind
          |> be_equal(Enum(["two"]))
          |> or_fail_with("Expected the second enum of the same connection")
        },
      ),
    ]),
    it(
      "describes a known type from the first load",
      fn(session: CatalogSession) {
        // Act
        let known =
          catalog.describe(
            session.catalog,
            23,
            Within(5000),
            session.connection,
          )

        // Assert
        known
        |> should
        |> be_ok
        |> be_equal(int4)
        |> or_fail_with("Expected int4 from the first load")
      },
    ),
    group("after an earlier catalog loaded a type of its transaction", [
      before_each(begin_with_types(
        "CREATE TYPE {schema}.private AS ENUM ('one')",
      )),
      before_each(find_type("{schema}.private")),
      before_each(load_found_type),
      it(
        "starts each catalog empty, so a new one never has the types of an earlier one",
        fn(session: CatalogSession) {
          // Act
          let answer =
            describe_in_new_catalog(session.type_id, first_driver_server)

          // Assert
          answer
          |> should
          |> be_ok
          |> be_error
          |> be_equal(UnknownType(session.type_id))
          |> or_fail_with("Expected UnknownType from the newer catalog")
        },
      ),
    ]),
  ]
}

fn watched_load_tests() {
  [
    before_each(start_test_watched_catalog(first_driver_server)),
    before_each(load_type(23)),
    before_each(load_unknown_type(unknown_type_id)),
    it(
      "starts one load for each lookup that does not find its type",
      fn(session: CatalogSession) {
        // Act
        let loads = received_catalog_events(session.events)

        // Assert
        loads
        |> should
        |> be_equal([LoadStarted(1), LoadStarted(2)])
        |> or_fail_with("Expected load 1, then load 2 for the unknown type")
      },
    ),
  ]
}

fn failed_load_tests() {
  [
    before_each(start_test_catalog(first_driver_server)),
    before_each(on_session_connection(run_setup_simple_query("BEGIN"))),
    group("in a failed transaction", [
      before_each(on_session_connection(run_failing_statement("SELECT 1/0"))),
      it(
        "gives the server's error when the load fails in a failed transaction",
        fn(session: CatalogSession) {
          // Act
          let described =
            catalog.describe(
              session.catalog,
              23,
              Within(5000),
              session.connection,
            )

          // Assert
          described
          |> should
          |> be_error
          |> extract_load_failure
          |> extract_fixed_statement_refusal_code
          |> be_equal("25P02")
          |> or_fail_with("Expected 25P02 from the load")
        },
      ),
    ]),
    it(
      "refuses the statement that fails the transaction",
      fn(session: CatalogSession) {
        // Act
        let division =
          run(statement("SELECT 1/0"), [], [], Within(5000), session.connection)

        // Assert
        division
        |> should
        |> be_error
        |> extract_run_refusal_code
        |> be_equal("22012")
        |> or_fail_with("Expected 22012 from the division by zero")
      },
    ),
  ]
}

fn process_tests() {
  [
    before_each(start_test_catalog(first_driver_server)),
    it(
      "gives CatalogProcessDown after the catalog stopped",
      fn(session: CatalogSession) {
        // Act
        catalog.stop(session.catalog)
        catalog.stop(session.catalog)
        let answer =
          catalog.describe(
            session.catalog,
            23,
            Within(5000),
            session.connection,
          )

        // Assert
        answer
        |> should
        |> be_error
        |> be_equal(CatalogProcessDown)
        |> or_fail_with("Expected CatalogProcessDown")
      },
    ),
  ]
}

// A connection that ends after a lookup of a user type ---------------------
//
// The blocked connection looks up a user type, so the catalog keeps a table
// for it and watches its process. The connection ends, and the catalog
// drops its table and goes on answering the other connection.

fn end_connection_after_lookup(
  race: LoadRace,
) -> Result(Result(TypeDescription, CatalogError), String) {
  let _unknown =
    catalog.describe(race.catalog, unknown_type_id, Within(5000), race.blocked)
  stop(race.blocked)
  Ok(catalog.describe(race.catalog, 23, Within(5000), race.other))
}

fn ended_connection_tests() -> TestSuite {
  describe(
    "a connection that ends after a lookup of a user type",
    race_act_setup(first_driver_server, run: end_connection_after_lookup),
    [
      it(
        "keeps answering the other connections",
        fn(shared: RaceOutcome(Result(TypeDescription, CatalogError))) {
          // Act
          let actual_value = shared.outcome

          // Assert
          actual_value
          |> should
          |> be_ok
          |> be_equal(int4)
          |> or_fail_with("Expected int4 after the other connection ended")
        },
      ),
    ],
  )
}

fn end_older_built_in_load_last(
  race: LoadRace,
) -> Result(OlderBuiltInLoad, String) {
  use blocking <- try(block_connection(
    race.control,
    race.blocked,
    race.lock_key,
  ))
  let waiting =
    start_caller(fn() {
      catalog.describe(race.catalog, 23, Within(10_000), race.blocked)
    })
  let _first_started = next_catalog_event(race.events)
  let during = catalog.describe(race.catalog, 25, Within(5000), race.other)
  use _unblocked <- try(unblock_connection(blocking))
  use waited <- try(caller_answer(waiting))
  Ok(OlderBuiltInLoad(during:, waited:))
}

fn older_built_in_load_tests() -> TestSuite {
  describe(
    "an older load of the built-in types that ends last",
    race_act_setup(first_driver_server, run: end_older_built_in_load_last),
    [
      it(
        "answers the built-in type of the newer load",
        fn(shared: RaceOutcome(OlderBuiltInLoad)) {
          // Act
          let actual_value = shared.outcome.during

          // Assert
          actual_value
          |> should
          |> be_ok
          |> be_equal(text_type)
          |> or_fail_with("Expected text from load 2")
        },
      ),
      it(
        "answers the lookup that waited from the built-in types",
        fn(shared: RaceOutcome(OlderBuiltInLoad)) {
          // Act
          let actual_value = shared.outcome.waited

          // Assert
          actual_value
          |> should
          |> be_ok
          |> be_equal(int4)
          |> or_fail_with("Expected int4 after load 1 ended last")
        },
      ),
    ],
  )
}

fn look_up_own_type_during_other_load(
  race: LoadRace,
) -> Result(OwnTypeDuringOtherLoad, String) {
  use _began <- try(begin_in_schema(
    race.schema,
    "CREATE TYPE {schema}.weather AS ENUM ('sunny', 'rainy')",
    race.blocked,
  ))
  use weather_id <- try(type_oid(race.schema <> ".weather", race.blocked))
  use blocking <- try(block_connection(
    race.control,
    race.blocked,
    race.lock_key,
  ))
  let own =
    start_caller(fn() {
      catalog.describe(race.catalog, weather_id, Within(10_000), race.blocked)
    })
  let _own_started = next_catalog_event(race.events)
  use _other_began <- try(begin_in_schema(
    race.schema <> "_other",
    "CREATE TYPE {schema}.place AS (street text, number int4)",
    race.other,
  ))
  use place_id <- try(type_oid(race.schema <> "_other.place", race.other))
  let other_answer =
    catalog.describe(race.catalog, place_id, Within(5000), race.other)
  use _unblocked <- try(unblock_connection(blocking))
  use own_answer <- try(caller_answer(own))
  Ok(OwnTypeDuringOtherLoad(other_answer:, own_answer:))
}

fn own_type_during_other_load_tests() -> TestSuite {
  describe(
    "a type of the caller's own transaction, while another connection loads",
    race_act_setup(first_driver_server, run: look_up_own_type_during_other_load),
    [
      it(
        "finds the enum that the caller's open transaction made",
        fn(shared: RaceOutcome(OwnTypeDuringOtherLoad)) {
          // Act
          let actual_value = shared.outcome.own_answer

          // Assert
          actual_value
          |> should
          |> be_ok
          |> extract_type_kind
          |> be_equal(Enum(["sunny", "rainy"]))
          |> or_fail_with(
            "Expected the enum of the caller's own open transaction",
          )
        },
      ),
      it(
        "finds the composite of the other connection's open transaction",
        fn(shared: RaceOutcome(OwnTypeDuringOtherLoad)) {
          // Act
          let actual_value = shared.outcome.other_answer

          // Assert
          actual_value
          |> should
          |> be_ok
          |> extract_type_kind
          |> be_equal(Composite([#("street", 25), #("number", 23)]))
          |> or_fail_with(
            "Expected the composite of the other connection's transaction",
          )
        },
      ),
    ],
  )
}

fn look_up_during_load(race: LoadRace) -> Result(DuringLoad, String) {
  use blocking <- try(block_connection(
    race.control,
    race.blocked,
    race.lock_key,
  ))
  let first =
    start_caller(fn() {
      catalog.describe(race.catalog, 23, Within(10_000), race.blocked)
    })
  let first_event = next_catalog_event(race.events)
  use _began <- try(begin_in_schema(
    race.schema,
    "CREATE TYPE {schema}.during AS ENUM ('one')",
    race.other,
  ))
  use type_id <- try(type_oid(race.schema <> ".during", race.other))
  let during = catalog.describe(race.catalog, type_id, Within(5000), race.other)
  use _unblocked <- try(unblock_connection(blocking))
  use first_answer <- try(caller_answer(first))
  let later_events = received_catalog_events(race.events)
  Ok(DuringLoad(first_event:, during:, later_events:, first_answer:))
}

fn lookup_during_load_tests() -> TestSuite {
  describe(
    "a lookup during a load",
    race_act_setup(first_driver_server, run: look_up_during_load),
    [
      it(
        "loads again for a lookup during a load, without waiting for it",
        fn(shared: RaceOutcome(DuringLoad)) {
          // Act
          let actual_value = shared.outcome.during

          // Assert
          actual_value
          |> should
          |> be_ok
          |> extract_type_kind
          |> be_equal(Enum(["one"]))
          |> or_fail_with(
            "Expected load 2 to find the new type while load 1 waited",
          )
        },
      ),
      it(
        "starts load 1 for the lookup that waits",
        fn(shared: RaceOutcome(DuringLoad)) {
          // Act
          let actual_value = shared.outcome.first_event

          // Assert
          actual_value
          |> should
          |> be_ok
          |> be_equal(LoadStarted(1))
          |> or_fail_with("Expected load 1 for the lookup that waits")
        },
      ),
      it(
        "starts only load 2 for the lookup during load 1",
        fn(shared: RaceOutcome(DuringLoad)) {
          // Act
          let actual_value = shared.outcome.later_events

          // Assert
          actual_value
          |> should
          |> be_equal([LoadStarted(2)])
          |> or_fail_with("Expected only load 2 after load 1 started")
        },
      ),
      it(
        "answers the lookup that waited from its own load",
        fn(shared: RaceOutcome(DuringLoad)) {
          // Act
          let actual_value = shared.outcome.first_answer

          // Assert
          actual_value
          |> should
          |> be_ok
          |> be_equal(int4)
          |> or_fail_with("Expected int4 for the lookup that waited")
        },
      ),
    ],
  )
}

fn look_up_known_during_load(
  race: LoadRace,
) -> Result(KnownDuringLoad, String) {
  use _loaded <- try(
    catalog.describe(race.catalog, 23, Within(5000), race.other)
    |> map_error(inspect),
  )
  let first_events = received_catalog_events(race.events)
  use blocking <- try(block_connection(
    race.control,
    race.blocked,
    race.lock_key,
  ))
  let waiting =
    start_caller(fn() {
      catalog.describe(
        race.catalog,
        unknown_type_id,
        Within(10_000),
        race.blocked,
      )
    })
  let second_event = next_catalog_event(race.events)
  let text = catalog.describe(race.catalog, 25, Within(5000), race.other)
  let events_during = received_catalog_events(race.events)
  use _unblocked <- try(unblock_connection(blocking))
  use waiting_answer <- try(caller_answer(waiting))
  Ok(KnownDuringLoad(
    first_events:,
    second_event:,
    text:,
    events_during:,
    waiting_answer:,
  ))
}

fn known_type_during_load_tests() -> TestSuite {
  describe(
    "a known type during a load",
    race_act_setup(first_driver_server, run: look_up_known_during_load),
    [
      it(
        "answers a known type during a load with the table it has",
        fn(shared: RaceOutcome(KnownDuringLoad)) {
          // Act
          let actual_value = shared.outcome.text

          // Assert
          actual_value
          |> should
          |> be_ok
          |> be_equal(TypeDescription(25, "pg_catalog", "text", Base))
          |> or_fail_with("Expected text from load 1 while load 2 waited")
        },
      ),
      it(
        "starts load 1 for the first lookup",
        fn(shared: RaceOutcome(KnownDuringLoad)) {
          // Act
          let actual_value = shared.outcome.first_events

          // Assert
          actual_value
          |> should
          |> be_equal([LoadStarted(1)])
          |> or_fail_with("Expected load 1 for the first lookup")
        },
      ),
      it(
        "starts load 2 for a lookup of an unknown type",
        fn(shared: RaceOutcome(KnownDuringLoad)) {
          // Act
          let actual_value = shared.outcome.second_event

          // Assert
          actual_value
          |> should
          |> be_ok
          |> be_equal(LoadStarted(2))
          |> or_fail_with("Expected load 2 for the unknown type")
        },
      ),
      it(
        "starts no load for a known type during a load",
        fn(shared: RaceOutcome(KnownDuringLoad)) {
          // Act
          let actual_value = shared.outcome.events_during

          // Assert
          actual_value
          |> should
          |> be_equal([])
          |> or_fail_with("Expected no load for text while load 2 waited")
        },
      ),
      it(
        "gives UnknownType to the lookup that waited for load 2",
        fn(shared: RaceOutcome(KnownDuringLoad)) {
          // Act
          let actual_value = shared.outcome.waiting_answer

          // Assert
          actual_value
          |> should
          |> be_error
          |> be_equal(UnknownType(unknown_type_id))
          |> or_fail_with("Expected UnknownType after load 2")
        },
      ),
    ],
  )
}

// As a child of a supervisor --------------------------------------------------

fn supervisor_tests() -> TestSuite {
  describe("as a child of a supervisor", value(Nil), [
    it("starts as a child of a supervisor", fn(_nothing) {
      // Arrange
      let supervisor =
        new(OneForOne)
        |> add(supervised(None))

      // Act
      let started = start_in_ended_owner(fn() { start(supervisor) })

      // Assert
      started
      |> should
      |> be_ok
      |> be_ok
      |> or_fail_with("Expected the supervisor to start the catalog")
    }),
  ])
}
