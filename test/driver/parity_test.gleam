//// The parity tests: behaviors that the Common Test suites of the pgo fork
//// proved, run on the driver, on the driver servers of PostgreSQL 16 to
//// 19. `test/driver/PARITY.md` maps each case of the fork to its test.
////
//// The public client checks out one real session per sequence. A proxy can
//// change one Bind on the wire to verify server errors and recovery.

import dream_postgres/config.{
  AuthorityFile, CacheStatements, CheckAuthorityAndHost, NoCertificateCheck,
  NoStatementCache, TlsOff, TlsRequired, get_connection_settings, host, tls,
}
import dream_postgres/error.{
  AuthorityFileUnreadable, ConnectClosed, ConnectFailed, FatalSeverity,
  HostNotFound, InvalidConfig, InvalidPort, ParameterCountMismatch,
  ServerHasNoTls, TlsFailed,
}
import dream_postgres/pool.{create_pool_child, create_pool_name}
import dream_postgres/raw.{type Cell, Binary, Null, Text}
import dream_test/context
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit_context.{
  type ContextNode, before_each, describe, group, it,
}
import driver/fake_server.{
  Answer, start_closing_server, start_fake_server, start_login_refusing_server,
}
import driver/servers.{
  type Server, driver_servers, first_driver_server, server_without_tls,
}
import fixtures/bind_refusals.{
  Extra, Missing, ShortUuid, read_after_uuid, read_mismatch, read_recovery,
  read_rejection,
}
import fixtures/login_probe.{read_login_code}
import fixtures/login_refusals.{
  read_closed, read_database_code, read_database_message, read_login_severity,
  read_refusal_code, read_refusal_severity,
}
import fixtures/member_health.{
  ServerTerminated, SocketClosed, SocketReset, read_idle_loss,
}
import fixtures/parity_session.{
  type Session, add_sql, add_statement, configure_session, create_session,
  read_acl, read_acl_row, read_failure, read_formats, read_names, read_null_acl,
  read_rows, read_settings, read_tag, require_failure, run_session,
}
import fixtures/pool_faults.{read_session_status, read_supervisor_status}
import fixtures/protocol_peer.{observe_connection, tls_refusal}
import fixtures/query_frames.{observe_sql}
import fixtures/reconnect.{read_prepared, read_restart}
import fixtures/server_pools.{config}
import gleam/bit_array.{from_string}
import gleam/int.{to_string}
import gleam/list.{append, map, try_map}
import gleam/result.{try}
import gleam/string.{join}
import matchers/be_equal_parts.{be_equal_parts}
import matchers/not_contain_text.{not_contain_text}

/// The printed form of the password `dream`, as a binary.
const printed_password = "<<\"dream\">>"

const terminate_own_session = "SELECT pg_terminate_backend(pg_backend_pid())"

// Startup parameters ------------------------------------------------------------

/// A test of the settings that a connection with the startup parameters
/// `parameters` has: `sql` gives the rows `expected`.
type SettingCase {
  SettingCase(
    name: String,
    setup: String,
    parameters: List(#(String, String)),
    sql: String,
    expected: List(List(Cell)),
  )
}

const application_name_setting = "SELECT current_setting('application_name')"

const three_settings =
  "SELECT current_setting('application_name'), current_setting('client_encoding'), current_setting('TimeZone')"

const three_settings_rows = [
  [Text(<<"billing">>), Text(<<"UTF8">>), Text(<<"Europe/Paris">>)],
]

// Requests ----------------------------------------------------------------------

const set_application_name = "SET application_name = 'testset'"

const insert_update_statements = [
  "CREATE TEMP TABLE parity_rows (id integer PRIMARY KEY, some_text text)",
  "INSERT INTO parity_rows (id, some_text) VALUES (1, 'hello')",
  "UPDATE parity_rows SET some_text = 'hello world'",
  "INSERT INTO parity_rows (id, some_text) VALUES (2, 'hello again')",
  "UPDATE parity_rows SET some_text = 'hello world' WHERE id = 1",
  "UPDATE parity_rows SET some_text = 'goodbye, all' WHERE id = 3",
  "SELECT * FROM parity_rows WHERE id = 3",
]

// Column type changes -------------------------------------------------------------

/// A column of type `from` with `value`, altered to `to` with `using`. The
/// value of the new type as text is `expected`.
type TypeChange {
  TypeChange(
    from: String,
    value: String,
    to: String,
    using: String,
    expected: String,
  )
}

const changing_select = "SELECT c FROM parity_change"

const returning_insert =
  "INSERT INTO parity_returning (v) VALUES (1) RETURNING w"

const returning_table =
  "CREATE TEMP TABLE parity_returning (v int4, w aclitem DEFAULT 'dream=r/dream')"

const returning_change =
  "ALTER TABLE parity_returning ALTER COLUMN w DROP DEFAULT; ALTER TABLE parity_returning ALTER COLUMN w TYPE int8 USING 1; ALTER TABLE parity_returning ALTER COLUMN w SET DEFAULT 5"

const returning_count = "SELECT count(*) FROM parity_returning"

const added_select = "SELECT * FROM parity_added"

/// A table with `column` and one row of `value`, that gets the column
/// `added`. The row then holds `expected`.
type AddedColumn {
  AddedColumn(
    setup: String,
    changed_name: String,
    name: String,
    column: String,
    value: String,
    added: String,
    expected: List(Cell),
  )
}

const transaction_select = "SELECT c FROM parity_in_transaction"

// Closed sockets ----------------------------------------------------------------

const missing_authority_file = "test/fixtures/ssl/parity_missing_ca.crt"

const missing_authority_tls =
  TlsRequired(
    CheckAuthorityAndHost(AuthorityFile(missing_authority_file)),
    False,
  )

const closing_tls = TlsRequired(NoCertificateCheck, False)

/// The tests of the parity suite. The describes run one after the other;
/// the tests of one describe run at the same time.
pub fn tests() -> TestSuite {
  suite.group("dream_postgres/driver parity with the pgo fork", [
    connection_tests(),
    proxied_tests(),
    unstarted_tests(),
    supervisor_tests(),
  ])
}

// Settings --------------------------------------------------------------------

// With a connection of its own ------------------------------------------------

fn connection_tests() -> TestSuite {
  describe(
    "with a connection of its own",
    context.value(create_session(first_driver_server.port)),
    [
      group("on each driver server", map(driver_servers(), server_tests)),
    ],
  )
}

fn server_tests(server: Server) -> ContextNode(Session) {
  group("PostgreSQL " <> to_string(server.version), [
    group("session settings", map(setting_cases(), setting_test(_, server))),
    group("sessions that the server ends", [
      before_each(configure_session(CacheStatements(512), server, _)),
      it(
        "gives the 57P01 of a session that the server ends during a run",
        fn(connection) {
          // Act
          let answer =
            run_session(connection, read_failure(terminate_own_session, _))

          // Assert
          answer
          |> should
          |> be_ok
          |> be_equal("57P01")
          |> or_fail_with("Expected ServerEndedConnection with 57P01")
        },
      ),
    ]),
    group("requests", request_tests(server)),
    group("the format of each column and parameter", format_tests(server)),
    group("a column type that changes, with named statements", [
      before_each(configure_session(CacheStatements(512), server, _)),
      ..map(type_changes(), cached_change_tests)
    ]),
    group("a column type that changes, with unnamed statements", [
      before_each(configure_session(NoStatementCache, server, _)),
      ..map(type_changes(), unnamed_change_tests)
    ]),
    group("statements after a schema change", schema_tests(server)),
  ])
}

fn setting_cases() -> List(SettingCase) {
  [
    SettingCase(
      name: "sets the caller's application_name",
      setup: "with application_name",
      parameters: [#("application_name", "billing")],
      sql: application_name_setting,
      expected: [[Text(<<"billing">>)]],
    ),
    SettingCase(
      name: "sets the default application_name when the caller gives none",
      setup: "with no parameter",
      parameters: [],
      sql: application_name_setting,
      expected: [[Text(<<"dream_postgres">>)]],
    ),
    SettingCase(
      name: "sets the caller's application_name in any case of its name",
      setup: "with Application_Name",
      parameters: [#("Application_Name", "billing")],
      sql: application_name_setting,
      expected: [[Text(<<"billing">>)]],
    ),
    SettingCase(
      name: "sets application_name between other parameters",
      setup: "with application_name between two parameters",
      parameters: [
        #("client_encoding", "UTF8"),
        #("application_name", "billing"),
        #("TimeZone", "Europe/Paris"),
      ],
      sql: three_settings,
      expected: three_settings_rows,
    ),
    SettingCase(
      name: "sets parameters in any order",
      setup: "with the parameters in another order",
      parameters: [
        #("TimeZone", "Europe/Paris"),
        #("application_name", "billing"),
        #("client_encoding", "UTF8"),
      ],
      sql: three_settings,
      expected: three_settings_rows,
    ),
  ]
}

fn setting_test(
  test_case: SettingCase,
  server: Server,
) -> ContextNode(Session) {
  group(test_case.setup, [
    it(test_case.name, fn(_context) {
      // Act
      let outcome =
        read_settings(server.port, test_case.parameters, test_case.sql)

      // Assert
      outcome
      |> should
      |> be_ok
      |> be_equal(test_case.expected)
      |> or_fail_with("Expected the settings of the session")
    }),
  ])
}

fn request_tests(server: Server) -> List(ContextNode(Session)) {
  [
    before_each(configure_session(CacheStatements(512), server, _)),
    it("gives the tag SET for a SET of a reported parameter", fn(connection) {
      // Act
      let outcomes =
        run_session(connection, fn(held) {
          use results <- try(observe_sql(set_application_name, held))
          Ok(map(results, fn(result) { result.tag }))
        })

      // Assert
      outcomes
      |> should
      |> be_ok
      |> be_equal(["SET"])
      |> or_fail_with("Expected the tag SET")
    }),
    group("after a SET of a reported parameter", set_tests()),
    group("with a wrong number of parameters", parameter_count_tests(server)),
    group("with a parameter that the server cannot read", refusal_tests(server)),
    group("with inserts and updates", insert_update_tests()),
    it("names each result column, so a decoder can name it", fn(connection) {
      // Act
      let outcome =
        run_session(connection, read_names(
          "SELECT 1 AS first_column, 'x' AS second_column, 2",
          _,
        ))

      // Assert
      outcome
      |> should
      |> be_ok
      |> be_equal(["first_column", "second_column", "?column?"])
      |> or_fail_with("Expected the name of each column")
    }),
  ]
}

fn set_tests() -> List(ContextNode(Session)) {
  [
    before_each(add_sql(set_application_name, _)),
    it("reports a SET of a parameter through SHOW", fn(connection) {
      // Act
      let parameter =
        run_session(connection, read_rows("SHOW application_name", _))

      // Assert
      parameter
      |> should
      |> be_ok
      |> be_equal([[Text(<<"testset">>)]])
      |> or_fail_with("Expected the SET in the server parameter")
    }),
    it("keeps a SET of a reported parameter as the setting", fn(connection) {
      // Act
      let outcome =
        run_session(connection, read_rows(application_name_setting, _))

      // Assert
      outcome
      |> should
      |> be_ok
      |> be_equal([[Text(<<"testset">>)]])
      |> or_fail_with("Expected the SET in the setting")
    }),
  ]
}

fn parameter_count_tests(server: Server) -> List(ContextNode(Session)) {
  [
    it("checks for missing parameters before Bind", fn(connection) {
      // Act
      let result = read_mismatch(connection, [])
      // Assert
      result
      |> should
      |> be_equal(Ok(ParameterCountMismatch(1, 0)))
      |> or_fail_with("Expected a missing value")
    }),
    it("checks for extra parameters before Bind", fn(connection) {
      // Act
      let result = read_mismatch(connection, [1, 2])
      // Assert
      result
      |> should
      |> be_equal(Ok(ParameterCountMismatch(1, 2)))
      |> or_fail_with("Expected an extra value")
    }),
    it(
      "gives the 08P01 of the server for a wrong number of parameters",
      fn(_context) {
        // Act
        let answer = read_rejection(server.port, Missing)

        // Assert
        answer
        |> should
        |> be_ok
        |> be_equal("08P01")
        |> or_fail_with("Expected 08P01 for no parameter")
      },
    ),
    it("gives the 08P01 of the server for too many parameters", fn(_context) {
      // Act
      let answer = read_rejection(server.port, Extra)

      // Assert
      answer
      |> should
      |> be_ok
      |> be_equal("08P01")
      |> or_fail_with("Expected 08P01 for two parameters")
    }),
    group("after the refusal", [
      it("gives the NULL of SELECT NULL after the refusal", fn(_context) {
        // Act
        let outcome = read_recovery(server.port)

        // Assert
        outcome
        |> should
        |> be_ok
        |> be_equal([[Null]])
        |> or_fail_with("Expected the NULL")
      }),
    ]),
  ]
}

fn refusal_tests(server: Server) -> List(ContextNode(Session)) {
  [
    it(
      "gives the 08P01 of the server for a parameter it cannot read",
      fn(_context) {
        // Act
        let answer = read_rejection(server.port, ShortUuid)

        // Assert
        answer
        |> should
        |> be_ok
        |> be_equal("08P01")
        |> or_fail_with("Expected 08P01 for the parameter")
      },
    ),
    group("after the refusal", [
      it("stays usable after the server refuses a parameter", fn(_context) {
        // Act
        let outcome = read_after_uuid(server.port)

        // Assert
        outcome
        |> should
        |> be_ok
        |> be_equal("CREATE TABLE")
        |> or_fail_with("Expected the CREATE TABLE after the refusal")
      }),
    ]),
  ]
}

fn insert_update_tests() -> List(ContextNode(Session)) {
  [
    it(
      "gives the tag and the rows of inserts, updates and selects",
      fn(connection) {
        // Act
        let outcomes =
          run_session(connection, fn(held) {
            try_map(insert_update_statements, read_tag(_, held))
          })

        // Assert
        outcomes
        |> should
        |> be_ok
        |> be_equal([
          "CREATE TABLE", "INSERT 0 1", "UPDATE 1", "INSERT 0 1", "UPDATE 1",
          "UPDATE 0", "SELECT 0",
        ])
        |> or_fail_with("Expected each tag in order")
      },
    ),
    group("after them", [
      before_each(add_sql(join(insert_update_statements, "; "), _)),
      it("gives the rows of the inserts and updates in order", fn(connection) {
        // Act
        let outcome =
          run_session(connection, read_rows(
            "SELECT * FROM parity_rows ORDER BY id",
            _,
          ))

        // Assert
        outcome
        |> should
        |> be_ok
        |> be_equal([
          [Text(<<"1">>), Text(<<"hello world">>)],
          [Text(<<"2">>), Text(<<"hello again">>)],
        ])
        |> or_fail_with("Expected the rows in order")
      }),
      it(
        "gives the columns of each row in the order of the select",
        fn(connection) {
          // Act
          let outcome =
            run_session(connection, read_rows(
              "SELECT some_text, id FROM parity_rows ORDER BY id",
              _,
            ))

          // Assert
          outcome
          |> should
          |> be_ok
          |> be_equal([
            [Text(<<"hello world">>), Text(<<"1">>)],
            [Text(<<"hello again">>), Text(<<"2">>)],
          ])
          |> or_fail_with("Expected the columns in the order of the select")
        },
      ),
    ]),
  ]
}

// Formats -----------------------------------------------------------------------

fn format_tests(server: Server) -> List(ContextNode(Session)) {
  [
    before_each(configure_session(CacheStatements(512), server, _)),
    it("gives each column in the format the caller asks for it", fn(connection) {
      // Act
      let outcome = run_session(connection, read_formats)

      // Assert
      outcome
      |> should
      |> be_ok
      |> be_equal([
        [
          Binary(<<1:32>>),
          Text(<<"dream=r/dream">>),
          Binary(<<2, 4:32, 1:32, 4:32, 3:32>>),
        ],
      ])
      |> or_fail_with("Expected binary, text and binary cells")
    }),
    it(
      "sends a text parameter for a type with no binary format",
      fn(connection) {
        // Act
        let outcome = run_session(connection, read_acl)

        // Assert
        outcome
        |> should
        |> be_ok
        |> be_equal([[Text(<<"dream=r/dream">>)]])
        |> or_fail_with("Expected the aclitem from its text")
      },
    ),
    it(
      "sends a NULL parameter for a type with no binary format",
      fn(connection) {
        // Act
        let outcome = run_session(connection, read_null_acl)

        // Assert
        outcome
        |> should
        |> be_ok
        |> be_equal([[Null]])
        |> or_fail_with("Expected a NULL aclitem")
      },
    ),
    group("with a table of an int4 and an aclitem", [
      before_each(add_sql(
        "CREATE TEMP TABLE parity_acl (id int4, acl aclitem)",
        _,
      )),
      it("writes and reads a row with binary and text cells", fn(connection) {
        // Act
        let outcome = run_session(connection, read_acl_row)

        // Assert
        outcome
        |> should
        |> be_ok
        |> be_equal([[Binary(<<7:32>>), Text(<<"dream=arw/dream">>)]])
        |> or_fail_with("Expected the row as it was written")
      }),
    ]),
  ]
}

fn type_changes() -> List(TypeChange) {
  [
    TypeChange("int8", "5", "float8", "c::float8", "5"),
    TypeChange(
      "timestamp",
      "'2020-01-02 03:04:05'",
      "timestamptz",
      "c::timestamptz",
      "2020-01-02 03:04:05+00",
    ),
    TypeChange(
      "int8",
      "1600000000",
      "timestamp",
      "to_timestamp(c)::timestamp",
      "2020-09-13 12:26:40",
    ),
    TypeChange(
      "int8",
      "5",
      "aclitem",
      "'dream=r/dream'::aclitem",
      "dream=r/dream",
    ),
    TypeChange("aclitem", "'dream=r/dream'", "int8", "1", "1"),
    TypeChange("int4", "7", "text", "c::text", "7"),
    TypeChange("float8", "1.5", "int8", "c::int8", "2"),
    TypeChange("int4", "7", "int8", "c::int8", "7"),
    TypeChange("int8", "7", "text", "c::text", "7"),
    TypeChange("int4", "7", "numeric", "c::numeric", "7"),
    TypeChange("text", "'top.a'", "ltree", "c::ltree", "top.a"),
  ]
}

fn change_name(change: TypeChange) -> String {
  change.from <> " to " <> change.to
}

/// The hooks that make the table, run the select two times, and alter the
/// column.
fn change_hooks(change: TypeChange) -> List(ContextNode(Session)) {
  [
    before_each(add_sql(
      "CREATE TEMP TABLE parity_change (c "
        <> change.from
        <> "); INSERT INTO parity_change VALUES ("
        <> change.value
        <> ")",
      _,
    )),
    before_each(add_statement(changing_select, _)),
    before_each(add_statement(changing_select, _)),
    before_each(add_sql(
      "ALTER TABLE parity_change ALTER COLUMN c TYPE "
        <> change.to
        <> " USING "
        <> change.using,
      _,
    )),
  ]
}

fn cached_change_tests(change: TypeChange) -> ContextNode(Session) {
  group(
    "from " <> change_name(change),
    append(change_hooks(change), [
      it(
        "describes the new columns for " <> change_name(change),
        fn(connection) {
          // Act
          let answer = run_session(connection, read_names(changing_select, _))

          // Assert
          answer
          |> should
          |> be_ok
          |> be_equal(["c"])
          |> or_fail_with("Expected the refreshed description")
        },
      ),
      group("after automatic revalidation", [
        before_each(add_statement(changing_select, _)),
        it(
          "reads the new value after revalidation for " <> change_name(change),
          fn(connection) {
            // Act
            let outcome = run_session(connection, read_rows(changing_select, _))

            // Assert
            outcome
            |> should
            |> be_ok
            |> be_equal([[Text(from_string(change.expected))]])
            |> or_fail_with("Expected the value of the new type")
          },
        ),
      ]),
    ]),
  )
}

fn unnamed_change_tests(change: TypeChange) -> ContextNode(Session) {
  group(
    "from " <> change_name(change),
    append(change_hooks(change), [
      it(
        "gives the new value at once for " <> change_name(change),
        fn(connection) {
          // Act
          let outcome = run_session(connection, read_rows(changing_select, _))

          // Assert
          outcome
          |> should
          |> be_ok
          |> be_equal([[Text(from_string(change.expected))]])
          |> or_fail_with("Expected the value of the new type")
        },
      ),
    ]),
  )
}

// Schema changes ------------------------------------------------------------------

fn schema_tests(server: Server) -> List(ContextNode(Session)) {
  [
    group("with a cache of 512 statements", [
      before_each(configure_session(CacheStatements(512), server, _)),
      group("a changed INSERT RETURNING", cached_returning_tests()),
      group(
        "a column added to a table",
        map(added_columns(), added_column_tests),
      ),
      group("a changed statement in a transaction", transaction_tests()),
    ]),
    group("with unnamed statements", [
      before_each(configure_session(NoStatementCache, server, _)),
      group("a changed INSERT RETURNING", unnamed_returning_tests()),
      group("a column added to an aclitem column", [
        before_each(add_sql(
          "CREATE TEMP TABLE parity_added (c aclitem); "
            <> "INSERT INTO parity_added VALUES ('dream=r/dream')",
          _,
        )),
        before_each(add_statement(added_select, _)),
        before_each(add_sql(
          "ALTER TABLE parity_added ADD COLUMN d int4 DEFAULT 3",
          _,
        )),
        it(
          "gives the added column at once with unnamed statements",
          fn(connection) {
            // Act
            let outcome = run_session(connection, read_rows(added_select, _))

            // Assert
            outcome
            |> should
            |> be_ok
            |> be_equal([[Text(<<"dream=r/dream">>), Text(<<"3">>)]])
            |> or_fail_with("Expected both columns")
          },
        ),
      ]),
    ]),
  ]
}

fn cached_returning_tests() -> List(ContextNode(Session)) {
  [
    before_each(add_sql(returning_table, _)),
    it(
      "gives the old default from an INSERT RETURNING before the change",
      fn(connection) {
        // Act
        let actual_value =
          run_session(connection, read_rows(returning_insert, _))

        // Assert
        actual_value
        |> should
        |> be_ok
        |> be_equal([[Text(<<"dream=r/dream">>)]])
        |> or_fail_with("Expected the default of the aclitem column")
      },
    ),
    group("after the change", [
      before_each(add_statement(returning_insert, _)),
      before_each(add_sql(returning_change, _)),

      it(
        "gives the new default from a changed INSERT RETURNING after revalidation",
        fn(connection) {
          // Act
          let actual_value =
            run_session(connection, read_rows(returning_insert, _))

          // Assert
          actual_value
          |> should
          |> be_ok
          |> be_equal([[Text(<<"5">>)]])
          |> or_fail_with("Expected the new default")
        },
      ),
      group("and the INSERT again", [
        before_each(add_statement(returning_insert, _)),
        it(
          "inserts one row for each run of a changed INSERT RETURNING",
          fn(connection) {
            // Act
            let actual_value =
              run_session(connection, read_rows(returning_count, _))

            // Assert
            actual_value
            |> should
            |> be_ok
            |> be_equal([[Text(<<"2">>)]])
            |> or_fail_with("Expected two rows in all")
          },
        ),
      ]),
    ]),
  ]
}

fn unnamed_returning_tests() -> List(ContextNode(Session)) {
  [
    before_each(add_sql(returning_table, _)),
    it(
      "gives the old default from an INSERT RETURNING, unnamed",
      fn(connection) {
        // Act
        let actual_value =
          run_session(connection, read_rows(returning_insert, _))

        // Assert
        actual_value
        |> should
        |> be_ok
        |> be_equal([[Text(<<"dream=r/dream">>)]])
        |> or_fail_with("Expected the default of the aclitem column")
      },
    ),
    group("after the change", [
      before_each(add_statement(returning_insert, _)),
      before_each(add_sql(returning_change, _)),
      it(
        "gives the new default from a changed INSERT RETURNING, unnamed",
        fn(connection) {
          // Act
          let actual_value =
            run_session(connection, read_rows(returning_insert, _))

          // Assert
          actual_value
          |> should
          |> be_ok
          |> be_equal([[Text(<<"5">>)]])
          |> or_fail_with("Expected the new default")
        },
      ),
      group("and the INSERT again", [
        before_each(add_statement(returning_insert, _)),
        it(
          "inserts one row for each changed INSERT RETURNING, unnamed",
          fn(connection) {
            // Act
            let actual_value =
              run_session(connection, read_rows(returning_count, _))

            // Assert
            actual_value
            |> should
            |> be_ok
            |> be_equal([[Text(<<"2">>)]])
            |> or_fail_with("Expected two rows in all")
          },
        ),
      ]),
    ]),
  ]
}

fn added_columns() -> List(AddedColumn) {
  [
    AddedColumn(
      setup: "a column added to an aclitem column",
      changed_name: "describes the new columns for a column added to a text column",
      name: "gives a column added to a text column after revalidation",
      column: "c aclitem",
      value: "'dream=r/dream'",
      added: "d int4 DEFAULT 3",
      expected: [Text(<<"dream=r/dream">>), Text(<<"3">>)],
    ),
    AddedColumn(
      setup: "an aclitem column added to an int4 column",
      changed_name: "describes the new columns for a text column added to a column",
      name: "gives a text column added to a column after revalidation",
      column: "c int4",
      value: "1",
      added: "d aclitem DEFAULT 'dream=r/dream'",
      expected: [Text(<<"1">>), Text(<<"dream=r/dream">>)],
    ),
  ]
}

fn added_column_tests(change: AddedColumn) -> ContextNode(Session) {
  group(change.setup, [
    before_each(add_sql(
      "CREATE TEMP TABLE parity_added ("
        <> change.column
        <> "); INSERT INTO parity_added VALUES ("
        <> change.value
        <> ")",
      _,
    )),
    before_each(add_statement(added_select, _)),
    before_each(add_sql(
      "ALTER TABLE parity_added ADD COLUMN " <> change.added,
      _,
    )),
    it(change.changed_name, fn(connection) {
      // Act
      let actual_value = run_session(connection, read_names(added_select, _))

      // Assert
      actual_value
      |> should
      |> be_ok
      |> be_equal(["c", "d"])
      |> or_fail_with("Expected the refreshed description with both columns")
    }),
    group("after automatic revalidation", [
      before_each(add_statement(added_select, _)),
      it(change.name, fn(connection) {
        // Act
        let actual_value = run_session(connection, read_rows(added_select, _))

        // Assert
        actual_value
        |> should
        |> be_ok
        |> be_equal([change.expected])
        |> or_fail_with("Expected both columns")
      }),
    ]),
  ])
}

fn transaction_tests() -> List(ContextNode(Session)) {
  [
    before_each(add_sql(
      "CREATE TEMP TABLE parity_in_transaction (c int8); "
        <> "INSERT INTO parity_in_transaction VALUES (5)",
      _,
    )),
    before_each(add_statement(transaction_select, _)),
    before_each(add_sql(
      "ALTER TABLE parity_in_transaction ALTER COLUMN c TYPE float8; BEGIN",
      _,
    )),
    it(
      "refuses a changed statement in a transaction with 0A000",
      fn(connection) {
        // Act
        let actual_value =
          run_session(connection, read_failure(transaction_select, _))

        // Assert
        actual_value
        |> should
        |> be_ok
        |> be_equal("0A000")
        |> or_fail_with("Expected 0A000")
      },
    ),
    group("after the refusal", [
      before_each(require_failure(transaction_select, "0A000", _)),
      it(
        "refuses the next statement of the failed transaction with 25P02",
        fn(connection) {
          // Act
          let actual_value =
            run_session(connection, read_failure("SELECT 1", _))

          // Assert
          actual_value
          |> should
          |> be_ok
          |> be_equal("25P02")
          |> or_fail_with("Expected 25P02")
        },
      ),
      group("and a ROLLBACK", [
        before_each(require_failure("SELECT 1", "25P02", _)),
        before_each(add_sql("ROLLBACK", _)),
        it(
          "refuses a changed statement in a transaction, then prepares it",
          fn(connection) {
            // Act
            let actual_value =
              run_session(connection, read_rows(transaction_select, _))

            // Assert
            actual_value
            |> should
            |> be_ok
            |> be_equal([[Text(<<"5">>)]])
            |> or_fail_with("Expected the float8 value")
          },
        ),
      ]),
    ]),
  ]
}

// With a proxied connection of its own --------------------------------------------

fn proxied_tests() -> TestSuite {
  describe("with a proxied connection of its own", context.value(Nil), [
    group("on each driver server", map(driver_servers(), session_tests)),
  ])
}

fn session_tests(server: Server) -> ContextNode(Nil) {
  group("PostgreSQL " <> to_string(server.version), [
    group("sessions that the server ends", [
      it("connects again when the server ends an idle session", fn(_context) {
        // Act
        let answer = read_idle_loss(server.port, ServerTerminated)

        // Assert
        answer
        |> should
        |> be_equal(Ok(#(ServerTerminated, True)))
        |> or_fail_with("Expected a new backend after termination")
      }),
      it("tells of a reset by the network as ConnectionReset", fn(_context) {
        // Act
        let answer = read_idle_loss(server.port, SocketReset)

        // Assert
        answer
        |> should
        |> be_equal(Ok(#(SocketReset, True)))
        |> or_fail_with("Expected a reset and a new backend")
      }),
      it("tells of a close by the network as SocketClosed", fn(_context) {
        // Act
        let answer = read_idle_loss(server.port, SocketClosed)

        // Assert
        answer
        |> should
        |> be_equal(Ok(#(SocketClosed, True)))
        |> or_fail_with("Expected an orderly close and a new backend")
      }),
      group("after the server ended the session during a run", [
        group("and the reconnect", [
          it(
            "runs on a new session after the server ended the last one",
            fn(_context) {
              // Act
              let answer = read_restart(server.port, "SELECT 1")

              // Assert
              answer
              |> should
              |> be_equal(Ok(1))
              |> or_fail_with("Expected the first run on the new session")
            },
          ),
          it("runs a statement again on the new session", fn(_context) {
            // Act
            let answer = read_restart(server.port, "SELECT 42")

            // Assert
            answer
            |> should
            |> be_equal(Ok(42))
            |> or_fail_with("Expected the repeated statement to work")
          }),
          it("prepares its statements again on the new session", fn(_context) {
            // Act
            let answer = read_prepared(server.port)

            // Assert
            answer
            |> should
            |> be_equal(Ok([[Text(<<"SELECT 42">>)]]))
            |> or_fail_with(
              "Expected one statement prepared on the new session",
            )
          }),
        ]),
      ]),
    ]),
  ])
}

// With no setup ---------------------------------------------------------------------

fn unstarted_tests() -> TestSuite {
  describe("with no setup", context.value(Nil), [
    group("on each driver server", map(driver_servers(), login_error_tests)),
    group("addresses", address_tests()),
    group("closed sockets", socket_tests()),
  ])
}

fn login_error_tests(server: Server) -> ContextNode(Nil) {
  group("PostgreSQL " <> to_string(server.version), [
    group("login errors", [
      it("reports 28P01 for a wrong password", fn(_context) {
        // Act
        let actual = read_login_code(server.port, "dream", "wrong")
        // Assert
        actual
        |> should
        |> be_equal(Ok("28P01"))
        |> or_fail_with(
          "Expected that the client reports 28P01 for a wrong password",
        )
      }),
      it("reports FATAL for a wrong password", fn(_context) {
        // Act
        let actual = read_login_severity(server.port)
        // Assert
        actual
        |> should
        |> be_equal(Ok(FatalSeverity))
        |> or_fail_with(
          "Expected that the client reports FATAL for a wrong password",
        )
      }),
      it("reports 3D000 for a nonexistent database", fn(_context) {
        // Act
        let actual = read_database_code(server.port)
        // Assert
        actual
        |> should
        |> be_equal(Ok("3D000"))
        |> or_fail_with(
          "Expected that the client reports 3D000 for a nonexistent database",
        )
      }),
      it("includes the missing database name in the message", fn(_context) {
        // Act
        let actual = read_database_message(server.port)
        // Assert
        actual
        |> should
        |> be_equal(Ok("database \"parity_no_such_database\" does not exist"))
        |> or_fail_with(
          "Expected that the client includes the missing database name in the message",
        )
      }),
    ]),
  ])
}

fn address_tests() -> List(ContextNode(Nil)) {
  [
    it("rejects a negative port", fn(_context) {
      // Act
      let actual = observe_connection(config(-1), "")
      // Assert
      actual
      |> should
      |> be_equal(Ok(InvalidConfig(InvalidPort(-1))))
      |> or_fail_with("Expected that the client rejects a negative port")
    }),
    it("accepts port one on an IPv4 loopback address", fn(_context) {
      // Act
      let actual = read_address("127.0.0.1", 1)
      // Assert
      actual
      |> should
      |> be_equal(Ok(#("127.0.0.1", 1)))
      |> or_fail_with(
        "Expected that the client accepts port one on an IPv4 loopback address",
      )
    }),
    it("accepts port 65535 on an IPv6 loopback address", fn(_context) {
      // Act
      let actual = read_address("::1", 65_535)
      // Assert
      actual
      |> should
      |> be_equal(Ok(#("::1", 65_535)))
      |> or_fail_with(
        "Expected that the client accepts port 65535 on an IPv6 loopback address",
      )
    }),
    it("identifies a host with no address", fn(_context) {
      // Act
      let actual =
        observe_connection(config(5432) |> host("no-such-host.invalid"), "")
      // Assert
      actual
      |> should
      |> be_equal(Ok(ConnectFailed(HostNotFound("no-such-host.invalid"))))
      |> or_fail_with(
        "Expected that the client identifies a host with no address",
      )
    }),
    it("requires TLS from a server without TLS", fn(_context) {
      // Act
      let actual =
        observe_connection(config(server_without_tls) |> tls(closing_tls), "")
      // Assert
      actual
      |> should
      |> be_equal(Ok(ConnectFailed(TlsFailed(ServerHasNoTls))))
      |> or_fail_with(
        "Expected that the client requires TLS from a server without TLS",
      )
    }),
  ]
}

fn read_address(address, number) {
  let settings = config(number) |> host(address)
  use _child <- result.map(create_pool_child(
    settings,
    name: create_pool_name("parity_address"),
  ))
  let endpoint = get_connection_settings(settings)
  #(endpoint.host, endpoint.port)
}

fn socket_tests() -> List(ContextNode(Nil)) {
  [
    group("when the server refuses the login", login_refusal_tests()),
    group("when the CA file cannot be read", authority_tests()),
    group("when the server closes", closing_tests()),
  ]
}

fn login_refusal_tests() -> List(ContextNode(Nil)) {
  [
    it("closes the socket after the login refusal", fn(_context) {
      // Act
      let actual = read_closed(start_login_refusing_server(), TlsOff)
      // Assert
      actual
      |> should
      |> be_equal(Ok(True))
      |> or_fail_with(
        "Expected that the client closes the socket after the login refusal",
      )
    }),
    it("keeps SQLSTATE 28P01 after a login refusal", fn(_context) {
      // Act
      let actual = read_refusal_code()
      // Assert
      actual
      |> should
      |> be_equal(Ok("28P01"))
      |> or_fail_with(
        "Expected that the client keeps SQLSTATE 28P01 after a login refusal",
      )
    }),
    it("keeps the FATAL severity after a login refusal", fn(_context) {
      // Act
      let actual = read_refusal_severity()
      // Assert
      actual
      |> should
      |> be_equal(Ok(FatalSeverity))
      |> or_fail_with(
        "Expected that the client keeps the FATAL severity after a login refusal",
      )
    }),
  ]
}

fn authority_tests() -> List(ContextNode(Nil)) {
  [
    it("closes the socket after an authority file failure", fn(_context) {
      // Act
      let actual =
        read_closed(start_fake_server(Answer(<<"S">>)), missing_authority_tls)
      // Assert
      actual
      |> should
      |> be_equal(Ok(True))
      |> or_fail_with(
        "Expected that the client closes the socket after an authority file failure",
      )
    }),
    it(
      "reports the missing authority file and operating system reason",
      fn(_context) {
        // Act
        let actual = read_missing_authority()
        // Assert
        actual
        |> should
        |> be_equal(
          Ok(
            ConnectFailed(
              TlsFailed(AuthorityFileUnreadable(
                missing_authority_file,
                "enoent",
              )),
            ),
          ),
        )
        |> or_fail_with(
          "Expected that the client reports the missing authority file and operating system reason",
        )
      },
    ),
  ]
}

fn read_missing_authority() {
  use #(number, _peer) <- try(start_fake_server(Answer(<<"S">>)))
  observe_connection(config(number) |> tls(missing_authority_tls), "")
}

fn closing_tests() -> List(ContextNode(Nil)) {
  [
    it("keeps the endpoint of a closed TLS connection", fn(_context) {
      // Act
      let actual =
        tls_refusal(start_closing_server(), ConnectClosed("localhost", _))
      // Assert
      actual
      |> should
      |> be_ok
      |> be_equal_parts
      |> or_fail_with(
        "Expected that the client keeps the endpoint of a closed TLS connection",
      )
    }),
    it(
      "closes the client socket after the server ends negotiation",
      fn(_context) {
        // Act
        let actual = read_closed(start_closing_server(), closing_tls)
        // Assert
        actual
        |> should
        |> be_equal(Ok(True))
        |> or_fail_with(
          "Expected that the client closes the client socket after the server ends negotiation",
        )
      },
    ),
  ]
}

// With a supervised connection of its own ---------------------------------------

fn supervisor_tests() -> TestSuite {
  describe("with a supervised connection of its own", context.value(Nil), [
    group("the password", [
      it("stays out of the status of the connection process", fn(_context) {
        // Act
        let actual_value = read_session_status()

        // Assert
        actual_value
        |> should
        |> be_ok
        |> not_contain_text(printed_password)
        |> or_fail_with("Expected no password in the status")
      }),
      it("stays out of the status of the supervisor", fn(_context) {
        // Act
        let actual_value = read_supervisor_status()

        // Assert
        actual_value
        |> should
        |> be_ok
        |> not_contain_text(printed_password)
        |> or_fail_with("Expected no password in the status")
      }),
    ]),
  ])
}
