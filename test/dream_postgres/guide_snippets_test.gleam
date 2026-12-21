//// Tests for the code of the README and of the guides on getting started,
//// connecting, pool tuning, queries, transactions and codecs: each file of
//// `test/snippets` that they show runs against the PostgreSQL 16 driver
//// server.

import dream_errors.{Failed, Invalid, NotFound, Retry, Timeout, Unavailable}
import dream_postgres/codec.{bool, jsonb}
import dream_postgres/config.{
  TimeoutAfter, default_config, set_pool_size, set_query_timeout,
}
import dream_postgres/error.{
  type PostgresError, NoConnection, NoRows, PostgresError,
}
import dream_postgres/pool.{create_pool_name}
import dream_postgres/query.{one, parameter, query, run_sql}
import dream_postgres/reconnect.{ReconnectStep}
import dream_postgres/row.{single}
import dream_postgres/sql_state.{UniqueViolation}
import dream_test/context.{setup}
import dream_test/matchers.{be_equal, be_error, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit_context.{before_all, describe, group, it}
import driver/servers.{first_driver_server}
import fixtures/driver_tls.{certificate_authority}
import fixtures/server_pools.{choose_version, start, stop}
import gleam/erlang/process.{receive}
import gleam/int.{to_string}
import gleam/option.{None, Some}
import gleam/result.{map, map_error, try}
import matchers/extract_driver_times.{extract_driver_times}
import matchers/have_kind_and_sql_state.{have_kind_and_sql_state}
import matchers/run_and_stop_pool.{run_and_stop_pool}
import matchers/run_and_stop_supervisor.{run_and_stop_supervisor}
import matchers/run_on_pool.{run_on_pool}
import matchers/run_on_pool_with_subject.{run_on_pool_with_subject}
import matchers/run_on_started_pool.{run_on_started_pool}
import matchers/run_with_example_tables.{run_with_example_tables}
import snippets/address_codec.{Address, address_codec}
import snippets/balance_report.{balance_report}
import snippets/balances.{balances}
import snippets/behind_pgbouncer.{behind_pgbouncer}
import snippets/busy_service.{busy_service}
import snippets/category_path_codec.{CategoryPath, category_path_codec}
import snippets/connect.{connect}
import snippets/count_users.{count_users}
import snippets/create_user.{create_user}
import snippets/database_target.{database_target}
import snippets/database_url.{connect_with_url}
import snippets/distant_server.{distant_server}
import snippets/dropped_error.{create_user_and_drop_error}
import snippets/email_taken.{is_email_taken}
import snippets/find_user.{find_user}
import snippets/find_users.{find_users}
import snippets/import_users.{import_users}
import snippets/list_users.{list_users}
import snippets/migration_config.{migration_config}
import snippets/mood_codec.{Sad, mood_codec}
import snippets/move_balance.{move_balance}
import snippets/move_money.{NotEnoughFunds, move_money}
import snippets/password_check.{password_matches}
import snippets/pool_events.{event_line, start_with_pool_events}
import snippets/reconnect_settings.{slow_reconnects, without_jitter}
import snippets/rename_user.{rename_user}
import snippets/server_notices.{notice_line, start_with_notices}
import snippets/sign_up.{sign_up}
import snippets/signup_answer.{signup_answer}
import snippets/supervised_pool.{current_database, start_supervisor}
import snippets/theme_json.{Theme, theme_document, theme_from_document}
import snippets/user_names.{user_names}
import snippets/user_row.{User}
import snippets/verified_tls.{verified_tls}

pub fn tests() -> TestSuite {
  describe(
    "the code of the guides on PostgreSQL 16",
    setup(start, teardown: stop),
    [
      group("connecting", [
        before_all(choose_version(first_driver_server.version)),
        ..connecting_tests()
      ]),
      group("queries", [
        before_all(choose_version(first_driver_server.version)),
        ..query_tests()
      ]),
      group("errors", [
        before_all(choose_version(first_driver_server.version)),
        ..error_tests()
      ]),
      group("transactions", [
        before_all(choose_version(first_driver_server.version)),
        ..transaction_tests()
      ]),
      group("codecs", [
        before_all(choose_version(first_driver_server.version)),
        ..codec_tests()
      ]),
    ],
  )
}

fn connecting_tests() {
  [
    it("connect.gleam starts a pool that answers", fn(_pools) {
      // Act
      let actual_value = connect(first_driver_server.port)

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> run_and_stop_pool(fn(connection) {
        query("SELECT 1") |> one(single(codec.int), connection)
      })
      |> be_ok()
      |> be_equal(1)
      |> or_fail_with("Expected the pool of connect to answer 1")
    }),
    it(
      "database_target.gleam names the database of a URL without its password",
      fn(_pools) {
        // Act
        let actual_value =
          database_target(
            "postgres://ada:fake-password@db.example.com:6000/app",
          )

        // Assert
        actual_value
        |> should
        |> be_ok()
        |> be_equal("ada@db.example.com:6000/app")
        |> or_fail_with("Expected the target ada@db.example.com:6000/app")
      },
    ),
    it("database_url.gleam starts a pool that answers", fn(_pools) {
      // Act
      let actual_value =
        connect_with_url(
          "postgres://dream:dream@localhost:"
          <> to_string(first_driver_server.port)
          <> "/dream_test?sslmode=disable",
        )

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> run_and_stop_pool(fn(connection) {
        query("SELECT 1") |> one(single(codec.int), connection)
      })
      |> be_ok()
      |> be_equal(1)
      |> or_fail_with("Expected the pool of the URL to answer 1")
    }),
    it("verified_tls.gleam connects over TLS to the test server", fn(_pools) {
      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> verified_tls(certificate_authority)
        |> should
        |> run_on_started_pool(fn(connection) {
          query("SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid()")
          |> one(single(bool), connection)
        })

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(True)
      |> or_fail_with("Expected a connection over TLS")
    }),
    it("slow_reconnects in reconnect_settings.gleam starts a pool", fn(_pools) {
      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> slow_reconnects
        |> should
        |> run_on_started_pool(fn(connection) {
          query("SELECT 1") |> one(single(codec.int), connection)
        })

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(1)
      |> or_fail_with("Expected the pool to answer 1")
    }),
    it(
      "without_jitter in reconnect_settings.gleam waits the capped delay",
      fn(_pools) {
        // Act
        let actual_value =
          ReconnectStep(
            attempt: 2,
            capped_delay_milliseconds: 2000,
            previous_wait_milliseconds: 1000,
          )
          |> without_jitter

        // Assert
        actual_value
        |> should
        |> be_equal(2000)
        |> or_fail_with("Expected a wait of 2000 ms")
      },
    ),
    it("behind_pgbouncer.gleam runs a query twice with no cache", fn(_pools) {
      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> behind_pgbouncer
        |> should
        |> run_on_started_pool(fn(connection) {
          use _first <- try(
            query("SELECT $1::int8")
            |> parameter(codec.int, 1)
            |> one(single(codec.int), connection),
          )
          query("SELECT $1::int8")
          |> parameter(codec.int, 2)
          |> one(single(codec.int), connection)
        })

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(2)
      |> or_fail_with("Expected the second run to answer 2")
    }),
    it("busy_service.gleam starts a pool of 20 connections", fn(_pools) {
      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> busy_service
        |> should
        |> run_on_started_pool(fn(connection) {
          query("SELECT 1") |> one(single(codec.int), connection)
        })

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(1)
      |> or_fail_with("Expected the pool to answer 1")
    }),
    it("migration_config.gleam lets a query run past the old limit", fn(_pools) {
      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> set_query_timeout(TimeoutAfter(milliseconds: 200))
        |> migration_config
        |> should
        |> run_on_started_pool(fn(connection) {
          query("SELECT 1 FROM pg_sleep(0.5)")
          |> one(single(codec.int), connection)
        })

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(1)
      |> or_fail_with("Expected the query to run for 500 ms")
    }),
    it("distant_server.gleam gives the driver each of its times", fn(_pools) {
      // Act
      let actual_value =
        default_config()
        |> distant_server
        |> should
        |> extract_driver_times()

      // Assert
      actual_value
      |> be_equal(#(3000, 15_000, 1000, 60_000, 5000))
      |> or_fail_with("Expected 3000, 15_000, 1000, 60_000 and 5000")
    }),
    it("server_notices.gleam sends a notice to the subject", fn(_pools) {
      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> start_with_notices

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> run_on_pool_with_subject(fn(connection, notice_subject) {
        let _ran =
          run_sql(
            "DO $$ BEGIN RAISE NOTICE 'the table is empty'; END $$",
            connection,
          )
        receive(notice_subject, 2000) |> map(notice_line)
      })
      |> be_ok()
      |> be_equal("NOTICE: the table is empty")
      |> or_fail_with("Expected the line of the notice")
    }),
    it("pool_events.gleam sends the first connect to the subject", fn(_pools) {
      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> set_pool_size(1)
        |> start_with_pool_events

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> run_on_pool_with_subject(fn(_connection, event_subject) {
        receive(event_subject, 5000) |> map(event_line)
      })
      |> be_ok()
      |> be_equal("connection 0 connected")
      |> or_fail_with("Expected the line of the first connect")
    }),
    it("supervised_pool.gleam reaches the pool by its name", fn(_pools) {
      // Arrange
      let pool_name = create_pool_name("guide_database")

      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> start_supervisor(pool_name)

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> run_and_stop_supervisor(fn(_supervisor) { current_database(pool_name) })
      |> be_ok()
      |> be_equal("dream_test")
      |> or_fail_with("Expected the database dream_test")
    }),
  ]
}

fn query_tests() {
  [
    it("create_user.gleam gives the stored user", fn(pools) {
      // Act
      let actual_value =
        pools
        |> should
        |> run_with_example_tables(create_user("ann@example.com", "Ann", _))

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(User(id: 1, email: "ann@example.com", name: "Ann"))
      |> or_fail_with("Expected the user Ann with the id 1")
    }),
    it("password_check.gleam takes the right password", fn(pools) {
      // Act
      let actual_value =
        pools
        |> should
        |> run_on_pool(password_matches(
          "correct horse",
          "4104d36f8da2c254349f85836793ebe029e0c957063a34c91c2e9203187b5631",
          _,
        ))

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(True)
      |> or_fail_with("Expected the password to match its hash")
    }),
    it("password_check.gleam refuses a wrong password", fn(pools) {
      // Act
      let actual_value =
        pools
        |> should
        |> run_on_pool(password_matches(
          "battery staple",
          "4104d36f8da2c254349f85836793ebe029e0c957063a34c91c2e9203187b5631",
          _,
        ))

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(False)
      |> or_fail_with("Expected another password not to match the hash")
    }),
    it("find_user.gleam finds a stored user", fn(pools) {
      // Act
      let actual_value =
        pools
        |> should
        |> run_with_example_tables(fn(connection) {
          use _ann <- try(create_user("ann@example.com", "Ann", connection))
          find_user("ann@example.com", connection)
        })

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(Some(User(id: 1, email: "ann@example.com", name: "Ann")))
      |> or_fail_with("Expected to find Ann")
    }),
    it("find_user.gleam gives None for an unknown email", fn(pools) {
      // Act
      let actual_value =
        pools
        |> should
        |> run_with_example_tables(find_user("nobody@example.com", _))

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(None)
      |> or_fail_with("Expected no user")
    }),
    it("list_users.gleam gives every user in order", fn(pools) {
      // Act
      let actual_value =
        pools
        |> should
        |> run_with_example_tables(fn(connection) {
          use _ann <- try(create_user("ann@example.com", "Ann", connection))
          use _bob <- try(create_user("bob@example.com", "Bob", connection))
          list_users(connection)
        })

      // Assert
      actual_value
      |> be_ok()
      |> be_equal([
        User(id: 1, email: "ann@example.com", name: "Ann"),
        User(id: 2, email: "bob@example.com", name: "Bob"),
      ])
      |> or_fail_with("Expected Ann, then Bob")
    }),
    it("rename_user.gleam changes one row", fn(pools) {
      // Act
      let actual_value =
        pools
        |> should
        |> run_with_example_tables(fn(connection) {
          use ann <- try(create_user("ann@example.com", "Ann", connection))
          rename_user(ann.id, "Anne", connection)
        })

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(1)
      |> or_fail_with("Expected 1 changed row")
    }),
    it("rename_user.gleam changes no row for an unknown id", fn(pools) {
      // Act
      let actual_value =
        pools
        |> should
        |> run_with_example_tables(rename_user(99, "Anne", _))

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(0)
      |> or_fail_with("Expected no changed row")
    }),
    it("count_users.gleam counts the users", fn(pools) {
      // Act
      let actual_value =
        pools
        |> should
        |> run_with_example_tables(fn(connection) {
          use _ann <- try(create_user("ann@example.com", "Ann", connection))
          count_users(connection)
        })

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(1)
      |> or_fail_with("Expected 1 user")
    }),
    it("user_names.gleam reads by position and by name", fn(pools) {
      // Act
      let actual_value =
        pools
        |> should
        |> run_with_example_tables(fn(connection) {
          use _ann <- try(create_user("ann@example.com", "Ann", connection))
          user_names(connection)
        })

      // Assert
      actual_value
      |> be_ok()
      |> be_equal([#(1, "Ann")])
      |> or_fail_with("Expected the id and the name of Ann")
    }),
    it("find_users.gleam finds the users of the ids", fn(pools) {
      // Act
      let actual_value =
        pools
        |> should
        |> run_with_example_tables(fn(connection) {
          use _ann <- try(create_user("ann@example.com", "Ann", connection))
          use _bob <- try(create_user("bob@example.com", "Bob", connection))
          find_users([2, 3], connection)
        })

      // Assert
      actual_value
      |> be_ok()
      |> be_equal([User(id: 2, email: "bob@example.com", name: "Bob")])
      |> or_fail_with("Expected only Bob")
    }),
    it("balances.gleam reads a missing account as None", fn(pools) {
      // Act
      let actual_value =
        pools
        |> should
        |> run_with_example_tables(fn(connection) {
          use _account <- try(sign_up("ann@example.com", "Ann", connection))
          use _bob <- try(create_user("bob@example.com", "Bob", connection))
          balances(connection)
        })

      // Assert
      actual_value
      |> be_ok()
      |> be_equal([#("ann@example.com", Some(0)), #("bob@example.com", None)])
      |> or_fail_with("Expected a balance for Ann and none for Bob")
    }),
  ]
}

fn error_tests() {
  [
    it("a taken email is a conflict on users_email_key", fn(pools) {
      // Act
      let actual_value =
        pools
        |> should
        |> run_with_example_tables(fn(connection) {
          use _ann <- try(create_user("ann@example.com", "Ann", connection))
          create_user("ann@example.com", "Ann", connection)
        })

      // Assert
      actual_value
      |> be_error()
      |> have_kind_and_sql_state()
      |> be_equal(#("conflict", Some(UniqueViolation)))
      |> or_fail_with("Expected a conflict with the SQLSTATE unique_violation")
    }),
    it("email_taken.gleam finds the taken email", fn(pools) {
      // Act
      let actual_value =
        pools
        |> should
        |> run_with_example_tables(fn(connection) {
          let _ann = create_user("ann@example.com", "Ann", connection)
          create_user("ann@example.com", "Ann", connection)
          |> map_error(is_email_taken)
        })

      // Assert
      actual_value
      |> be_error()
      |> be_equal(True)
      |> or_fail_with("Expected the taken email")
    }),
    it("signup_answer.gleam answers 201 for a new user", fn(pools) {
      // Act
      let actual_value =
        pools
        |> should
        |> run_with_example_tables(fn(connection) {
          create_user("ann@example.com", "Ann", connection) |> signup_answer
        })

      // Assert
      actual_value
      |> be_equal(#(201, "Welcome."))
      |> or_fail_with("Expected 201")
    }),
    it("signup_answer.gleam answers 409 for a taken email", fn(pools) {
      // Act
      let actual_value =
        pools
        |> should
        |> run_with_example_tables(fn(connection) {
          let _ann = create_user("ann@example.com", "Ann", connection)
          create_user("ann@example.com", "Ann", connection) |> signup_answer
        })

      // Assert
      actual_value
      |> be_equal(#(409, "That email has an account already."))
      |> or_fail_with("Expected 409")
    }),
    it("signup_answer.gleam: a refused value answers 400", fn(_pools) {
      // Act
      let actual_value =
        signup_answer(Error(Invalid("null value", no_connection()))).0

      // Assert
      actual_value
      |> should
      |> be_equal(400)
      |> or_fail_with("Expected 400")
    }),
    it("signup_answer.gleam: a deadlock answers 503", fn(_pools) {
      // Act
      let actual_value =
        signup_answer(Error(Retry("deadlock detected", no_connection(), None))).0

      // Assert
      actual_value
      |> should
      |> be_equal(503)
      |> or_fail_with("Expected 503")
    }),
    it("signup_answer.gleam: an unavailable database answers 503", fn(_pools) {
      // Act
      let actual_value =
        signup_answer(Error(Unavailable("refused", no_connection()))).0

      // Assert
      actual_value
      |> should
      |> be_equal(503)
      |> or_fail_with("Expected 503")
    }),
    it("signup_answer.gleam: a timed-out query answers 503", fn(_pools) {
      // Act
      let actual_value =
        signup_answer(Error(Timeout("canceled", no_connection()))).0

      // Assert
      actual_value
      |> should
      |> be_equal(503)
      |> or_fail_with("Expected 503")
    }),
    it("signup_answer.gleam: a missing row answers 500", fn(_pools) {
      // Act
      let actual_value = signup_answer(Error(NotFound("no row", no_row()))).0

      // Assert
      actual_value
      |> should
      |> be_equal(500)
      |> or_fail_with("Expected 500")
    }),
    it("signup_answer.gleam: a failed query answers 500", fn(_pools) {
      // Act
      let actual_value =
        signup_answer(Error(Failed("syntax error", no_connection()))).0

      // Assert
      actual_value
      |> should
      |> be_equal(500)
      |> or_fail_with("Expected 500")
    }),
  ]
}

fn no_row() -> PostgresError {
  PostgresError(query_name: None, sql: None, reason: NoRows)
}

fn no_connection() -> PostgresError {
  PostgresError(query_name: None, sql: None, reason: NoConnection)
}

fn transaction_tests() {
  [
    it("move_money.gleam moves the money", fn(pools) {
      // Act
      let actual_value =
        pools
        |> should
        |> run_with_example_tables(fn(connection) {
          let _ann = sign_up("ann@example.com", "Ann", connection)
          let _bob = sign_up("bob@example.com", "Bob", connection)
          let _filled =
            run_sql(
              "UPDATE accounts SET balance = 100 WHERE id = 1",
              connection,
            )
          let moved = move_money(1, 2, 40, connection)
          #(moved, balances(connection))
        })

      // Assert
      actual_value
      |> be_equal(#(
        Ok(Nil),
        Ok([#("ann@example.com", Some(60)), #("bob@example.com", Some(40))]),
      ))
      |> or_fail_with("Expected 60 in the first account and 40 in the second")
    }),
    it("move_money.gleam rolls back when the funds are too low", fn(pools) {
      // Act
      let actual_value =
        pools
        |> should
        |> run_with_example_tables(fn(connection) {
          let _ann = sign_up("ann@example.com", "Ann", connection)
          let _bob = sign_up("bob@example.com", "Bob", connection)
          let _filled =
            run_sql("UPDATE accounts SET balance = 40 WHERE id = 1", connection)
          let refused = move_money(1, 2, 1000, connection)
          #(refused, balances(connection))
        })

      // Assert
      actual_value
      |> be_equal(#(
        Error(Invalid(
          "not enough funds",
          NotEnoughFunds(balance: 40, wanted: 1000),
        )),
        Ok([#("ann@example.com", Some(40)), #("bob@example.com", Some(0))]),
      ))
      |> or_fail_with("Expected NotEnoughFunds and no change")
    }),
    it("sign_up.gleam gives the id of the new account", fn(pools) {
      // Act
      let actual_value =
        pools
        |> should
        |> run_with_example_tables(sign_up("ann@example.com", "Ann", _))

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(1)
      |> or_fail_with("Expected the account 1")
    }),
    it("balance_report.gleam counts users and sums balances", fn(pools) {
      // Act
      let actual_value =
        pools
        |> should
        |> run_with_example_tables(fn(connection) {
          let _ann = sign_up("ann@example.com", "Ann", connection)
          let _filled = run_sql("UPDATE accounts SET balance = 70", connection)
          balance_report(connection)
        })

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(#(1, 70))
      |> or_fail_with("Expected 1 user and a total of 70")
    }),
    it("move_balance.gleam moves the whole balance", fn(pools) {
      // Act
      let actual_value =
        pools
        |> should
        |> run_with_example_tables(fn(connection) {
          let _ann = sign_up("ann@example.com", "Ann", connection)
          let _bob = sign_up("bob@example.com", "Bob", connection)
          let _filled =
            run_sql("UPDATE accounts SET balance = 25 WHERE id = 1", connection)
          let moved = move_balance(connection, from: 1, to: 2)
          #(moved, balances(connection))
        })

      // Assert
      actual_value
      |> be_equal(#(
        Ok(25),
        Ok([#("ann@example.com", Some(0)), #("bob@example.com", Some(25))]),
      ))
      |> or_fail_with("Expected 25 to move from Ann to Bob")
    }),
    it("move_balance.gleam rolls back when an account is missing", fn(pools) {
      // Act
      let actual_value =
        pools
        |> should
        |> run_with_example_tables(fn(connection) {
          let _ann = sign_up("ann@example.com", "Ann", connection)
          let _filled = run_sql("UPDATE accounts SET balance = 25", connection)
          let _missing = move_balance(connection, from: 1, to: 9)
          balances(connection)
        })

      // Assert
      actual_value
      |> be_ok()
      |> be_equal([#("ann@example.com", Some(25))])
      |> or_fail_with("Expected the balance of Ann to stay 25")
    }),
    it("import_users.gleam skips a taken email and keeps the others", fn(pools) {
      // Act
      let actual_value =
        pools
        |> should
        |> run_with_example_tables(fn(connection) {
          let imported =
            import_users(
              [
                #("ann@example.com", "Ann"),
                #("ann@example.com", "Ann again"),
                #("bob@example.com", "Bob"),
              ],
              connection,
            )
          #(imported, count_users(connection))
        })

      // Assert
      actual_value
      |> be_equal(#(Ok(2), Ok(2)))
      |> or_fail_with("Expected 2 users stored")
    }),
    it(
      "dropped_error.gleam fails at commit with the failed statement",
      fn(pools) {
        // Act
        let actual_value =
          pools
          |> should
          |> run_with_example_tables(fn(connection) {
            let _ann = create_user("ann@example.com", "Ann", connection)
            create_user_and_drop_error("ann@example.com", "Ann", connection)
          })

        // Assert
        actual_value
        |> be_error()
        |> have_kind_and_sql_state()
        |> be_equal(#("failed", Some(UniqueViolation)))
        |> or_fail_with(
          "Expected failed, with the unique violation as the cause",
        )
      },
    ),
  ]
}

fn codec_tests() {
  [
    it("mood_codec.gleam writes and reads an enum", fn(pools) {
      // Act
      let actual_value =
        pools
        |> should
        |> run_with_example_tables(fn(connection) {
          use Nil <- try(run_sql(
            "CREATE TYPE mood AS ENUM ('happy', 'sad')",
            connection,
          ))
          query("SELECT $1::mood")
          |> parameter(mood_codec(), Sad)
          |> one(single(mood_codec()), connection)
        })

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(Sad)
      |> or_fail_with("Expected Sad")
    }),
    it("address_codec.gleam writes and reads a composite", fn(pools) {
      // Arrange
      let address = Address(street: "1 Main St", city: None)

      // Act
      let actual_value =
        pools
        |> should
        |> run_with_example_tables(fn(connection) {
          use Nil <- try(run_sql(
            "CREATE TYPE address AS (street text, city text)",
            connection,
          ))
          query("SELECT $1::address")
          |> parameter(address_codec(), address)
          |> one(single(address_codec()), connection)
        })

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(address)
      |> or_fail_with("Expected the same address")
    }),
    it("category_path_codec.gleam writes and reads an ltree", fn(pools) {
      // Arrange
      let path = CategoryPath(labels: ["shop", "books", "poetry"])

      // Act
      let actual_value =
        pools
        |> should
        |> run_on_pool(fn(connection) {
          query("SELECT $1::ltree")
          |> parameter(category_path_codec(), path)
          |> one(single(category_path_codec()), connection)
        })

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(path)
      |> or_fail_with("Expected the same path")
    }),
    it("theme_json.gleam writes and reads a jsonb document", fn(pools) {
      // Arrange
      let theme = Theme(dark: True, font_size: 14)

      // Act
      let actual_value =
        pools
        |> should
        |> run_on_pool(fn(connection) {
          query("SELECT $1::jsonb")
          |> parameter(jsonb, theme_document(theme))
          |> one(single(jsonb), connection)
          |> map(theme_from_document)
        })

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(Ok(theme))
      |> or_fail_with("Expected the same theme")
    }),
  ]
}
