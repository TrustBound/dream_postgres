//// The options of a pool: TLS, the statement cache, the notices subject
//// and the pool events subject, with the mapping of each to the driver.

import dream_postgres/codec.{bool, int}
import dream_postgres/config.{
  AuthorityCertificates, AuthorityFile, CacheStatements, CheckAuthority,
  CheckAuthorityAndHost, ConnectFailed, Connected, Disconnected, Free, Held,
  NoCertificateCheck, NoStatementCache, Reconnected, Refused, Replacing,
  Returned, Stopping, SystemAuthorities, TlsOff, TlsPreferred, TlsRequired,
  Waiting, default_config, port, set_cancel_timeout, set_checkout_timeout,
  set_connect_timeout, set_health_check_interval, set_pool_events, set_pool_size,
  set_reconnect_delays, set_return_rollback_timeout, set_setup_timeout,
  set_statement_cache, tls,
}
import dream_postgres/error.{
  ClientEncodingChanged, InvalidCancelTimeout, InvalidCheckoutTimeout,
  InvalidConfig, InvalidConnectTimeout, InvalidHealthCheckInterval,
  InvalidReconnectDelays, InvalidReturnRollbackTimeout, InvalidSetupTimeout,
  InvalidStatementCacheLimit, NoConnection, ServerHasNoTls, TlsFailed,
  UndecodableServerMessage,
}
import dream_postgres/internal/driver/connection/event as connection_event
import dream_postgres/internal/driver/connection/settings.{UnnamedStatements} as connection_settings
import dream_postgres/internal/driver/pool/pool_event.{
  HoldRefused, HoldWaiting, MemberConnectFailed, MemberConnected,
  MemberDisconnected, MemberFree, MemberHeld, MemberReconnected, MemberReplacing,
  MemberReturned, PoolStopping,
}
import dream_postgres/internal/driver/pool/pool_failure.{HoldDeadlinePassed}
import dream_postgres/internal/driver/transport.{
  DirectNegotiation, NoTls, PostgresNegotiation, PreferTls, RequireTls,
}
import dream_postgres/pool.{
  create_named_connection, create_pool_child, create_pool_name,
  run_with_connection, start_pool, stop_pool,
}
import dream_postgres/query.{all, one, query, run_sql}
import dream_postgres/row.{single}
import dream_test/matchers.{
  be_equal, be_error, be_ok, contain, contain_string, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import driver/servers.{first_driver_server, server_without_tls}
import fixtures/driver_tls.{certificate_authority}
import fixtures/postgres_failure.{without_query}
import fixtures/server_pools
import fixtures/server_reports.{unique_violation}
import gleam/erlang/process.{new_subject}
import gleam/result.{try}
import matchers/extract_driver_times.{extract_driver_times}
import matchers/extract_notice_message.{extract_notice_message}
import matchers/extract_tree_notice_detail.{extract_tree_notice_detail}
import matchers/have_cause.{have_cause}
import matchers/have_reason.{have_reason}
import matchers/map_pool_event.{map_pool_event}
import matchers/map_server_notice.{map_server_notice}
import matchers/map_statement_cache.{map_statement_cache}
import matchers/map_tls.{map_tls}
import matchers/receive_all_messages.{receive_all_messages}
import matchers/receive_message.{receive_message}
import matchers/run_on_started_pool.{run_on_started_pool}
import matchers/run_on_supervised_pool.{run_on_supervised_pool}

/// The mapping of each option to the driver, with no server.
pub fn unit_tests() -> TestSuite {
  describe("the options of a pool, with no server", [
    tls_mapping_tests(),
    statement_cache_mapping_tests(),
    group("notices", [
      it("a notice report keeps its message", fn() {
        // Act
        let actual_value =
          unique_violation("NOTICE")
          |> should
          |> map_server_notice()

        // Assert
        actual_value
        |> extract_notice_message()
        |> be_equal("duplicate key value violates unique constraint")
        |> or_fail_with("Expected the message of the report")
      }),
    ]),
    pool_event_mapping_tests(),
    time_setting_tests(),
  ])
}

/// The options of a pool on the driver servers.
pub fn tests() -> TestSuite {
  describe("the options of a pool, on a server", [
    tls_tests(),
    statement_cache_tests(),
    notice_tests(),
    client_encoding_tests(),
    pool_event_tests(),
  ])
}

fn time_setting_tests() {
  group("the time settings", [
    it("the defaults reach the driver", fn() {
      // Act
      let actual_value =
        default_config()
        |> should
        |> extract_driver_times()

      // Assert
      actual_value
      |> be_equal(#(5000, 10_000, 2000, 30_000, 5000))
      |> or_fail_with("Expected 5000, 10_000, 2000, 30_000 and 5000")
    }),
    it("connect_timeout reaches the transport of the driver", fn() {
      // Act
      let actual_value =
        default_config()
        |> set_connect_timeout(3000)
        |> should
        |> extract_driver_times()

      // Assert
      actual_value
      |> be_equal(#(3000, 10_000, 2000, 30_000, 5000))
      |> or_fail_with("Expected the connect timeout 3000")
    }),
    it("setup_timeout reaches the connection of the driver", fn() {
      // Act
      let actual_value =
        default_config()
        |> set_setup_timeout(15_000)
        |> should
        |> extract_driver_times()

      // Assert
      actual_value
      |> be_equal(#(5000, 15_000, 2000, 30_000, 5000))
      |> or_fail_with("Expected the setup timeout 15_000")
    }),
    it("cancel_timeout reaches the connection of the driver", fn() {
      // Act
      let actual_value =
        default_config()
        |> set_cancel_timeout(1000)
        |> should
        |> extract_driver_times()

      // Assert
      actual_value
      |> be_equal(#(5000, 10_000, 1000, 30_000, 5000))
      |> or_fail_with("Expected the cancel timeout 1000")
    }),
    it("health_check_interval reaches the driver pool", fn() {
      // Act
      let actual_value =
        default_config()
        |> set_health_check_interval(60_000)
        |> should
        |> extract_driver_times()

      // Assert
      actual_value
      |> be_equal(#(5000, 10_000, 2000, 60_000, 5000))
      |> or_fail_with("Expected the health check interval 60_000")
    }),
    it("return_rollback_timeout reaches the driver pool", fn() {
      // Act
      let actual_value =
        default_config()
        |> set_return_rollback_timeout(7000)
        |> should
        |> extract_driver_times()

      // Assert
      actual_value
      |> be_equal(#(5000, 10_000, 2000, 30_000, 7000))
      |> or_fail_with("Expected the return rollback timeout 7000")
    }),
    it("a checkout timeout below 1 stops the pool from starting", fn() {
      // Act
      let actual_value =
        set_checkout_timeout(default_config(), 0)
        |> start_pool

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(InvalidConfig(InvalidCheckoutTimeout(0)))
      |> or_fail_with("Expected the config to be refused at start")
    }),
    it(
      "a negative checkout timeout stops the supervised pool from starting",
      fn() {
        // Act
        let actual_value =
          set_checkout_timeout(default_config(), -5)
          |> create_pool_child(name: create_pool_name("refused_time_setting"))

        // Assert
        actual_value
        |> should
        |> be_error()
        |> have_cause()
        |> have_reason()
        |> be_equal(InvalidConfig(InvalidCheckoutTimeout(-5)))
        |> or_fail_with("Expected the config to be refused when supervised")
      },
    ),
    it("a first reconnect delay of 0 stops the pool from starting", fn() {
      // Act
      let actual_value =
        set_reconnect_delays(
          default_config(),
          first_delay_milliseconds: 0,
          longest_delay_milliseconds: 10_000,
        )
        |> start_pool

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(InvalidConfig(InvalidReconnectDelays(0, 10_000)))
      |> or_fail_with("Expected the config to be refused at start")
    }),
    it(
      "a negative first reconnect delay stops the supervised pool from starting",
      fn() {
        // Act
        let actual_value =
          set_reconnect_delays(
            default_config(),
            first_delay_milliseconds: -5,
            longest_delay_milliseconds: 10_000,
          )
          |> create_pool_child(name: create_pool_name("refused_time_setting"))

        // Assert
        actual_value
        |> should
        |> be_error()
        |> have_cause()
        |> have_reason()
        |> be_equal(InvalidConfig(InvalidReconnectDelays(-5, 10_000)))
        |> or_fail_with("Expected the config to be refused when supervised")
      },
    ),
    it(
      "a longest reconnect delay below the first stops the pool from starting",
      fn() {
        // Act
        let actual_value =
          set_reconnect_delays(
            default_config(),
            first_delay_milliseconds: 500,
            longest_delay_milliseconds: 100,
          )
          |> start_pool

        // Assert
        actual_value
        |> should
        |> be_error()
        |> have_cause()
        |> have_reason()
        |> be_equal(InvalidConfig(InvalidReconnectDelays(500, 100)))
        |> or_fail_with("Expected the config to be refused at start")
      },
    ),
    it("a statement cache limit of 0 stops the pool from starting", fn() {
      // Act
      let actual_value =
        set_statement_cache(default_config(), CacheStatements(0))
        |> start_pool

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(InvalidConfig(InvalidStatementCacheLimit(0)))
      |> or_fail_with("Expected the config to be refused at start")
    }),
    it(
      "a negative statement cache limit stops the supervised pool from starting",
      fn() {
        // Act
        let actual_value =
          set_statement_cache(default_config(), CacheStatements(-3))
          |> create_pool_child(name: create_pool_name("refused_time_setting"))

        // Assert
        actual_value
        |> should
        |> be_error()
        |> have_cause()
        |> have_reason()
        |> be_equal(InvalidConfig(InvalidStatementCacheLimit(-3)))
        |> or_fail_with("Expected the config to be refused when supervised")
      },
    ),
    it("a connect timeout below 1 stops the pool from starting", fn() {
      // Act
      let actual_value =
        set_connect_timeout(default_config(), 0)
        |> start_pool

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(InvalidConfig(InvalidConnectTimeout(0)))
      |> or_fail_with("Expected the config to be refused at start")
    }),
    it(
      "a connect timeout below 1 stops the supervised pool from starting",
      fn() {
        // Act
        let actual_value =
          set_connect_timeout(default_config(), 0)
          |> create_pool_child(name: create_pool_name("refused_time_setting"))

        // Assert
        actual_value
        |> should
        |> be_error()
        |> have_cause()
        |> have_reason()
        |> be_equal(InvalidConfig(InvalidConnectTimeout(0)))
        |> or_fail_with("Expected the config to be refused when supervised")
      },
    ),
    it("a setup timeout below 1 stops the pool from starting", fn() {
      // Act
      let actual_value =
        set_setup_timeout(default_config(), 0)
        |> start_pool

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(InvalidConfig(InvalidSetupTimeout(0)))
      |> or_fail_with("Expected the config to be refused at start")
    }),
    it("a setup timeout below 1 stops the supervised pool from starting", fn() {
      // Act
      let actual_value =
        set_setup_timeout(default_config(), 0)
        |> create_pool_child(name: create_pool_name("refused_time_setting"))

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(InvalidConfig(InvalidSetupTimeout(0)))
      |> or_fail_with("Expected the config to be refused when supervised")
    }),
    it("a cancel timeout below 1 stops the pool from starting", fn() {
      // Act
      let actual_value =
        set_cancel_timeout(default_config(), -5)
        |> start_pool

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(InvalidConfig(InvalidCancelTimeout(-5)))
      |> or_fail_with("Expected the config to be refused at start")
    }),
    it("a cancel timeout below 1 stops the supervised pool from starting", fn() {
      // Act
      let actual_value =
        set_cancel_timeout(default_config(), -5)
        |> create_pool_child(name: create_pool_name("refused_time_setting"))

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(InvalidConfig(InvalidCancelTimeout(-5)))
      |> or_fail_with("Expected the config to be refused when supervised")
    }),
    it("a health check interval below 1 stops the pool from starting", fn() {
      // Act
      let actual_value =
        set_health_check_interval(default_config(), 0)
        |> start_pool

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(InvalidConfig(InvalidHealthCheckInterval(0)))
      |> or_fail_with("Expected the config to be refused at start")
    }),
    it(
      "a health check interval below 1 stops the supervised pool from starting",
      fn() {
        // Act
        let actual_value =
          set_health_check_interval(default_config(), 0)
          |> create_pool_child(name: create_pool_name("refused_time_setting"))

        // Assert
        actual_value
        |> should
        |> be_error()
        |> have_cause()
        |> have_reason()
        |> be_equal(InvalidConfig(InvalidHealthCheckInterval(0)))
        |> or_fail_with("Expected the config to be refused when supervised")
      },
    ),
    it("a return rollback timeout below 1 stops the pool from starting", fn() {
      // Act
      let actual_value =
        set_return_rollback_timeout(default_config(), 0)
        |> start_pool

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(InvalidConfig(InvalidReturnRollbackTimeout(0)))
      |> or_fail_with("Expected the config to be refused at start")
    }),
    it(
      "a return rollback timeout below 1 stops the supervised pool from starting",
      fn() {
        // Act
        let actual_value =
          set_return_rollback_timeout(default_config(), 0)
          |> create_pool_child(name: create_pool_name("refused_time_setting"))

        // Assert
        actual_value
        |> should
        |> be_error()
        |> have_cause()
        |> have_reason()
        |> be_equal(InvalidConfig(InvalidReturnRollbackTimeout(0)))
        |> or_fail_with("Expected the config to be refused when supervised")
      },
    ),
  ])
}

fn tls_mapping_tests() {
  group("TLS", [
    it("TlsOff is no TLS", fn() {
      // Act
      let actual_value =
        TlsOff
        |> should
        |> map_tls()

      // Assert
      actual_value
      |> be_equal(NoTls)
      |> or_fail_with("Expected NoTls")
    }),
    it("TlsPreferred prefers TLS", fn() {
      // Act
      let actual_value =
        TlsPreferred
        |> should
        |> map_tls()

      // Assert
      actual_value
      |> be_equal(PreferTls)
      |> or_fail_with("Expected PreferTls")
    }),
    it("a direct TLS with no check negotiates directly", fn() {
      // Act
      let actual_value =
        TlsRequired(check: NoCertificateCheck, direct: True)
        |> should
        |> map_tls()

      // Assert
      actual_value
      |> be_equal(RequireTls(transport.NoCertificateCheck, DirectNegotiation))
      |> or_fail_with("Expected RequireTls with no check, negotiated directly")
    }),
    it("a check of the system authorities asks the server first", fn() {
      // Act
      let actual_value =
        TlsRequired(check: CheckAuthority(SystemAuthorities), direct: False)
        |> should
        |> map_tls()

      // Assert
      actual_value
      |> be_equal(RequireTls(
        transport.CheckAuthority(transport.SystemAuthorities),
        PostgresNegotiation,
      ))
      |> or_fail_with("Expected RequireTls with the system authorities")
    }),
    it("a check of the authority file and the host keeps the path", fn() {
      // Act
      let actual_value =
        TlsRequired(
          check: CheckAuthorityAndHost(AuthorityFile("ca.crt")),
          direct: False,
        )
        |> should
        |> map_tls()

      // Assert
      actual_value
      |> be_equal(RequireTls(
        transport.CheckAuthorityAndHost(transport.AuthorityFile("ca.crt")),
        PostgresNegotiation,
      ))
      |> or_fail_with("Expected RequireTls with the authority file")
    }),
    it("a check of authority certificates keeps the certificates", fn() {
      // Act
      let actual_value =
        TlsRequired(
          check: CheckAuthority(AuthorityCertificates([<<1, 2, 3>>])),
          direct: False,
        )
        |> should
        |> map_tls()

      // Assert
      actual_value
      |> be_equal(RequireTls(
        transport.CheckAuthority(transport.AuthorityCertificates([<<1, 2, 3>>])),
        PostgresNegotiation,
      ))
      |> or_fail_with("Expected RequireTls with the certificates")
    }),
  ])
}

fn statement_cache_mapping_tests() {
  group("the statement cache", [
    it("CacheStatements keeps its limit", fn() {
      // Act
      let actual_value =
        CacheStatements(limit: 64)
        |> should
        |> map_statement_cache()

      // Assert
      actual_value
      |> be_equal(connection_settings.CacheStatements(limit: 64))
      |> or_fail_with("Expected CacheStatements(64)")
    }),
    it("NoStatementCache prepares unnamed statements", fn() {
      // Act
      let actual_value =
        NoStatementCache
        |> should
        |> map_statement_cache()

      // Assert
      actual_value
      |> be_equal(UnnamedStatements)
      |> or_fail_with("Expected UnnamedStatements")
    }),
  ])
}

fn pool_event_mapping_tests() {
  group("pool events", [
    it("a member that connected is Connected", fn() {
      // Act
      let actual_value =
        MemberConnected(slot: 1)
        |> should
        |> map_pool_event("db", 5432)

      // Assert
      actual_value
      |> be_equal(Connected(slot: 1))
      |> or_fail_with("Expected Connected(1)")
    }),
    it("a member that lost its session is Disconnected with the reason", fn() {
      // Act
      let actual_value =
        MemberDisconnected(
          slot: 2,
          error: connection_event.ConnectionLost(
            connection_event.ClosedAfterDeadline,
          ),
        )
        |> should
        |> map_pool_event("db", 5432)

      // Assert
      actual_value
      |> be_equal(Disconnected(
        slot: 2,
        reason: without_query(error.ConnectionLost(error.ClosedAfterDeadline)),
      ))
      |> or_fail_with("Expected Disconnected(2) with ClosedAfterDeadline")
    }),
    it("a member that connected again is Reconnected", fn() {
      // Act
      let actual_value =
        MemberReconnected(slot: 3)
        |> should
        |> map_pool_event("db", 5432)

      // Assert
      actual_value
      |> be_equal(Reconnected(slot: 3))
      |> or_fail_with("Expected Reconnected(3)")
    }),
    it("a failed connect is ConnectFailed with the reason", fn() {
      // Act
      let actual_value =
        MemberConnectFailed(slot: 0, error: connection_event.SetupTimedOut)
        |> should
        |> map_pool_event("db", 5432)

      // Assert
      actual_value
      |> be_equal(ConnectFailed(
        slot: 0,
        error: without_query(error.ConnectFailed(error.SetupTimedOut)),
      ))
      |> or_fail_with("Expected ConnectFailed(0) with SetupTimedOut")
    }),
    it("a member that is replaced is Replacing", fn() {
      // Act
      let actual_value =
        MemberReplacing(slot: 1)
        |> should
        |> map_pool_event("db", 5432)

      // Assert
      actual_value
      |> be_equal(Replacing(slot: 1))
      |> or_fail_with("Expected Replacing(1)")
    }),
    it("a free member is Free", fn() {
      // Act
      let actual_value =
        MemberFree(slot: 1)
        |> should
        |> map_pool_event("db", 5432)

      // Assert
      actual_value
      |> be_equal(Free(slot: 1))
      |> or_fail_with("Expected Free(1)")
    }),
    it("a hold that waits is Waiting with the count", fn() {
      // Act
      let actual_value =
        HoldWaiting(waiting: 4)
        |> should
        |> map_pool_event("db", 5432)

      // Assert
      actual_value
      |> be_equal(Waiting(count: 4))
      |> or_fail_with("Expected Waiting(4)")
    }),
    it("a held member is Held", fn() {
      // Act
      let actual_value =
        MemberHeld(slot: 2)
        |> should
        |> map_pool_event("db", 5432)

      // Assert
      actual_value
      |> be_equal(Held(slot: 2))
      |> or_fail_with("Expected Held(2)")
    }),
    it("a returned member is Returned", fn() {
      // Act
      let actual_value =
        MemberReturned(slot: 2)
        |> should
        |> map_pool_event("db", 5432)

      // Assert
      actual_value
      |> be_equal(Returned(slot: 2))
      |> or_fail_with("Expected Returned(2)")
    }),
    it("a refused hold is Refused with the reason", fn() {
      // Act
      let actual_value =
        HoldRefused(error: HoldDeadlinePassed)
        |> should
        |> map_pool_event("db", 5432)

      // Assert
      actual_value
      |> be_equal(Refused(error: without_query(NoConnection)))
      |> or_fail_with("Expected Refused with NoConnection")
    }),
    it("a pool that stops is Stopping", fn() {
      // Act
      let actual_value =
        PoolStopping
        |> should
        |> map_pool_event("db", 5432)

      // Assert
      actual_value
      |> be_equal(Stopping)
      |> or_fail_with("Expected Stopping")
    }),
  ])
}

fn tls_tests() {
  group("TLS", [
    it("TlsRequired with the test authority connects", fn() {
      // Arrange
      let required =
        TlsRequired(
          check: CheckAuthorityAndHost(AuthorityFile(certificate_authority)),
          direct: False,
        )

      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> tls(required)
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
    it("TlsOff connects with no TLS", fn() {
      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> tls(TlsOff)
        |> should
        |> run_on_started_pool(fn(connection) {
          query("SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid()")
          |> one(single(bool), connection)
        })

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(False)
      |> or_fail_with("Expected a connection with no TLS")
    }),
    it("the default refuses a server with no TLS", fn() {
      // Act
      let actual_value =
        config.default_config()
        |> port(server_without_tls)
        |> set_pool_size(1)
        |> should
        |> run_on_started_pool(fn(connection) {
          query("SELECT 1") |> all(single(int), connection)
        })

      // Assert
      actual_value
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(error.ConnectFailed(TlsFailed(ServerHasNoTls)))
      |> or_fail_with("Expected the TLS failure ServerHasNoTls")
    }),
  ])
}

fn statement_cache_tests() {
  group("the statement cache", [
    it("NoStatementCache runs queries with no named statement", fn() {
      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> config.set_statement_cache(NoStatementCache)
        |> should
        |> run_on_started_pool(fn(connection) {
          run_with_connection(connection, run: fn(held) {
            use _rows <- try(query("SELECT 1") |> all(single(int), held))
            query("SELECT count(*)::int FROM pg_prepared_statements")
            |> one(single(int), held)
          })
        })

      // Assert
      actual_value
      |> be_ok()
      |> be_ok()
      |> be_equal(0)
      |> or_fail_with("Expected no named statement on the connection")
    }),
  ])
}

fn notice_tests() {
  group("notices", [
    it("the NOTICE of a statement reaches the subject", fn() {
      // Arrange
      let notices = new_subject()

      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> config.notices(notices)
        |> should
        |> run_on_started_pool(fn(connection) {
          run_sql("DROP TABLE IF EXISTS missing_table_x", connection)
        })

      // Assert
      actual_value
      |> receive_message(notices, within: 5000)
      |> extract_notice_message()
      |> be_equal("table \"missing_table_x\" does not exist, skipping")
      |> or_fail_with("Expected the notice of the DROP")
    }),
    it(
      "a query tree with a cut character arrives with U+FFFD in its place",
      fn() {
        // Arrange
        let notices = new_subject()

        // Act
        let actual_value =
          server_pools.config(first_driver_server.port)
          |> set_pool_size(1)
          |> config.notices(notices)
          |> should
          |> run_on_started_pool(fn(connection) {
            run_with_connection(connection, run: fn(held) {
              use _ <- try(run_sql(print_query_trees, held))
              run_sql(query_with_a_cut_tree, held)
            })
          })

        // Assert
        actual_value
        |> receive_all_messages(notices, within: 500)
        |> extract_tree_notice_detail()
        |> contain_string("\u{FFFD}")
        |> or_fail_with("Expected U+FFFD for the cut character")
      },
    ),
  ])
}

fn client_encoding_tests() {
  group("client_encoding", [
    it("a change of client_encoding closes the connection", fn() {
      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> set_pool_size(1)
        |> should
        |> run_on_started_pool(fn(connection) {
          run_sql("SET client_encoding = 'LATIN1'", connection)
        })

      // Assert
      actual_value
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(UndecodableServerMessage(ClientEncodingChanged("LATIN1")))
      |> or_fail_with("Expected ClientEncodingChanged with LATIN1")
    }),
  ])
}

// The settings that make PostgreSQL send the rewritten query tree of each
// statement as a LOG notice.
const print_query_trees =
  "SET debug_print_rewritten = on; SET debug_pretty_print = on; SET client_min_messages = log"

// A query whose tree PostgreSQL 16 to 19 cut inside the character 本 of
// 日本語3: the line of the column names passes 78 bytes there.
const query_with_a_cut_tree =
  "SELECT * FROM (SELECT 0 AS \"日本語0\", 1 AS \"日本語1\", 2 AS \"日本語2\", 3 AS \"日本語3\", 4 AS \"日本語4\") AS t"

fn pool_event_tests() {
  group("pool events", [
    it("Connected arrives after the start", fn() {
      // Arrange
      let events = new_subject()

      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> set_pool_size(1)
        |> set_pool_events(events)
        |> should
        |> run_on_started_pool(fn(connection) {
          query("SELECT 1") |> all(single(int), connection)
        })

      // Assert
      actual_value
      |> receive_all_messages(events, within: 100)
      |> contain(Connected(slot: 0))
      |> or_fail_with("Expected Connected(0)")
    }),
    it("Held arrives when a query holds the connection", fn() {
      // Arrange
      let events = new_subject()

      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> set_pool_size(1)
        |> set_pool_events(events)
        |> should
        |> run_on_started_pool(fn(connection) {
          query("SELECT 1") |> all(single(int), connection)
        })

      // Assert
      actual_value
      |> receive_all_messages(events, within: 100)
      |> contain(Held(slot: 0))
      |> or_fail_with("Expected Held(0)")
    }),
    it("Returned arrives when the query ends", fn() {
      // Arrange
      let events = new_subject()

      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> set_pool_size(1)
        |> set_pool_events(events)
        |> should
        |> run_on_started_pool(fn(connection) {
          query("SELECT 1") |> all(single(int), connection)
        })

      // Assert
      actual_value
      |> receive_all_messages(events, within: 100)
      |> contain(Returned(slot: 0))
      |> or_fail_with("Expected Returned(0)")
    }),
    it("Stopping arrives before stop returns", fn() {
      // Arrange
      let events = new_subject()

      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> set_pool_size(1)
        |> set_pool_events(events)
        |> should
        |> run_on_started_pool(fn(connection) {
          query("SELECT 1") |> all(single(int), connection)
        })

      // Assert
      actual_value
      |> receive_all_messages(events, within: 0)
      |> contain(Stopping)
      |> or_fail_with("Expected Stopping")
    }),
    it("a stop of a pool that stopped already does nothing", fn() {
      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> set_pool_size(1)
        |> should
        |> run_on_started_pool(stop_pool)

      // Assert
      actual_value
      |> be_equal(Nil)
      |> or_fail_with("Expected the second stop to do nothing")
    }),
    it("a supervised pool sends its events", fn() {
      // Arrange
      let events = new_subject()
      let name = create_pool_name("supervised_pool_events")

      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> set_pool_size(1)
        |> set_pool_events(events)
        |> should
        |> run_on_supervised_pool(name, fn(_supervisor) {
          all(query("SELECT 1"), single(int), create_named_connection(name))
        })

      // Assert
      actual_value
      |> receive_all_messages(events, within: 200)
      |> contain(Held(slot: 0))
      |> or_fail_with("Expected Held(0) from the supervised pool")
    }),
  ])
}
