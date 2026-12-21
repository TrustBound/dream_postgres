//// The options of a pool: TLS, the statement cache, the notices subject
//// and the pool events subject, with the mapping of each to the driver.

import dream_postgres/codec.{bool, int}
import dream_postgres/config.{
  AuthorityCertificates, AuthorityFile, CacheStatements, CheckAuthority,
  CheckAuthorityAndHost, ConnectFailed, Connected, Disconnected, Free, Held,
  NoCertificateCheck, NoStatementCache, Reconnected, Refused, Replacing,
  Returned, Stopping, SystemAuthorities, TimeoutAfter, TlsOff, TlsPreferred,
  TlsRequired, Waiting, default_config, port, set_cancel_timeout,
  set_checkout_timeout, set_connect_timeout, set_health_check_interval,
  set_pool_events, set_pool_size, set_query_timeout, set_reconnect_delays,
  set_return_rollback_timeout, set_setup_timeout, set_statement_cache, tls,
}
import dream_postgres/error.{
  AuthorityFileUnreadable, ClientEncodingChanged, ClosedAfterDeadline,
  ConnectionLost, InvalidCancelTimeout, InvalidCheckoutTimeout, InvalidConfig,
  InvalidConnectTimeout, InvalidHealthCheckInterval, InvalidReconnectDelays,
  InvalidReturnRollbackTimeout, InvalidSetupTimeout, InvalidStatementCacheLimit,
  NoConnection, ServerHasNoTls, SetupTimedOut, TlsFailed,
  UndecodableServerMessage, UnknownAuthority,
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
import driver/fake_server.{start_silent_server}
import driver/proxy.{close_client, freeze, next_kept, start_proxy, stop_proxy}
import driver/servers.{first_driver_server, server_without_tls}
import driver/test_files.{read_pem_certificate}
import fixtures/driver_tls.{certificate_authority}
import fixtures/postgres_failure.{without_query}
import fixtures/server_pools
import gleam/erlang/process.{new_subject, receive}
import gleam/list.{reverse}
import gleam/result.{map_error, try}
import gleam/string.{inspect}
import matchers/extract_driver_times.{extract_driver_times}
import matchers/extract_notice_message.{extract_notice_message}
import matchers/extract_tree_notice_detail.{extract_tree_notice_detail}
import matchers/have_cause.{have_cause}
import matchers/have_reason.{have_reason}
import matchers/receive_all_messages.{receive_all_messages}
import matchers/receive_message.{receive_message}
import matchers/run_on_started_pool.{run_on_started_pool}
import matchers/run_on_supervised_pool.{run_on_supervised_pool}

/// The mapping of each option to the driver, with no server.
pub fn unit_tests() -> TestSuite {
  describe("the options of a pool, with no server", [
    time_setting_tests(),
  ])
}

/// The options of a pool on the driver servers.
pub fn tests() -> TestSuite {
  describe("the options of a pool, on a server", [
    tls_mapping_tests(),
    statement_cache_mapping_tests(),
    tls_tests(),
    statement_cache_tests(),
    notice_tests(),
    client_encoding_tests(),
    pool_event_mapping_tests(),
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
  group("TLS negotiation", [
    it("TlsOff is no TLS", fn() {
      // Arrange
      let setting = TlsOff

      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> tls(setting)
        |> set_pool_size(1)
        |> should
        |> run_on_started_pool(read_tls)

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(False)
      |> or_fail_with(
        "Expected the server to confirm the TLS setting or its precise refusal",
      )
    }),
    it("TlsPreferred prefers TLS", fn() {
      // Arrange
      let setting = TlsPreferred

      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> tls(setting)
        |> set_pool_size(1)
        |> should
        |> run_on_started_pool(read_tls)

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(True)
      |> or_fail_with(
        "Expected the server to confirm the TLS setting or its precise refusal",
      )
    }),
    it("a direct TLS with no check negotiates directly", fn() {
      // Arrange
      let setting = TlsRequired(check: NoCertificateCheck, direct: True)

      // Act
      let actual_value =
        server_pools.config(5442)
        |> tls(setting)
        |> set_pool_size(1)
        |> should
        |> run_on_started_pool(read_tls)

      // Assert
      actual_value
      |> be_ok()
      |> be_equal(True)
      |> or_fail_with(
        "Expected the server to confirm the TLS setting or its precise refusal",
      )
    }),
    it("a check of the system authorities refuses the local test CA", fn() {
      // Arrange
      let setting =
        TlsRequired(check: CheckAuthority(SystemAuthorities), direct: False)

      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> tls(setting)
        |> set_pool_size(1)
        |> should
        |> run_on_started_pool(read_tls)

      // Assert
      actual_value
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(error.ConnectFailed(TlsFailed(UnknownAuthority)))
      |> or_fail_with(
        "Expected the server to confirm the TLS setting or its precise refusal",
      )
    }),
    it("a check of the authority file and the host keeps the path", fn() {
      // Arrange
      let setting =
        TlsRequired(
          check: CheckAuthorityAndHost(AuthorityFile(
            "test/fixtures/ssl/missing.crt",
          )),
          direct: False,
        )

      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> tls(setting)
        |> set_pool_size(1)
        |> should
        |> run_on_started_pool(read_tls)

      // Assert
      actual_value
      |> be_error()
      |> have_cause()
      |> have_reason()
      |> be_equal(
        error.ConnectFailed(
          TlsFailed(AuthorityFileUnreadable(
            "test/fixtures/ssl/missing.crt",
            "enoent",
          )),
        ),
      )
      |> or_fail_with(
        "Expected the server to confirm the TLS setting or its precise refusal",
      )
    }),
    it("a check of authority certificates uses the supplied DER", fn() {
      // Act
      let actual_value = {
        use certificate <- try(read_pem_certificate(certificate_authority))
        let setting =
          TlsRequired(
            check: CheckAuthority(AuthorityCertificates([certificate])),
            direct: False,
          )
        use connection <- try(
          server_pools.config(first_driver_server.port)
          |> tls(setting)
          |> start_pool
          |> map_error(inspect),
        )
        let answer = read_tls(connection)
        stop_pool(connection)
        answer |> map_error(inspect)
      }

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal(True)
      |> or_fail_with("Expected the certificate to verify the server")
    }),
  ])
}

fn read_tls(connection) {
  query("SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid()")
  |> one(single(bool), connection)
}

fn statement_cache_mapping_tests() {
  group("statement lifetime", [
    it("CacheStatements keeps its limit", fn() {
      // Act
      let actual_value = count_prepared(CacheStatements(limit: 2))

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal(2)
      |> or_fail_with("Expected only the two most recent statements")
    }),
    it("NoStatementCache prepares unnamed statements", fn() {
      // Act
      let actual_value = count_prepared(NoStatementCache)

      // Assert
      actual_value
      |> should
      |> be_ok()
      |> be_equal(0)
      |> or_fail_with("Expected no named statements")
    }),
  ])
}

fn count_prepared(setting) {
  use connection <- try(
    server_pools.config(first_driver_server.port)
    |> set_pool_size(1)
    |> set_statement_cache(setting)
    |> start_pool,
  )
  let answer = read_cache(connection)
  stop_pool(connection)
  answer
}

fn read_cache(connection) {
  use _one <- try(one(query("SELECT 1"), single(int), connection))
  use _two <- try(one(query("SELECT 2"), single(int), connection))
  one(
    query("SELECT count(*)::int FROM pg_prepared_statements"),
    single(int),
    connection,
  )
}

fn pool_event_mapping_tests() {
  group("pool event details", [
    it("a member that connected is Connected", fn() {
      // Act
      let events = observe_checkout()

      // Assert
      events
      |> should
      |> be_ok()
      |> contain(Connected(slot: 0))
      |> or_fail_with("Expected Connected on the pool subject")
    }),
    it("a member that lost its session is Disconnected with the reason", fn() {
      // Act
      let events = observe_reconnect(lose_query)

      // Assert
      events
      |> should
      |> be_ok()
      |> contain(Disconnected(
        slot: 0,
        reason: without_query(ConnectionLost(ClosedAfterDeadline)),
      ))
      |> or_fail_with("Expected Disconnected on the pool subject")
    }),
    it("a member that connected again is Reconnected", fn() {
      // Act
      let events = observe_reconnect(close_session)

      // Assert
      events
      |> should
      |> be_ok()
      |> contain(Reconnected(slot: 0))
      |> or_fail_with("Expected Reconnected on the pool subject")
    }),
    it("a failed connect is ConnectFailed with the reason", fn() {
      // Act
      let events = observe_login()

      // Assert
      events
      |> should
      |> be_ok()
      |> contain(ConnectFailed(
        slot: 0,
        error: without_query(error.ConnectFailed(SetupTimedOut)),
      ))
      |> or_fail_with("Expected ConnectFailed on the pool subject")
    }),
    it("a member that is replaced is Replacing", fn() {
      // Act
      let events = observe_network(delay_rollback)

      // Assert
      events
      |> should
      |> be_ok()
      |> contain(Replacing(slot: 0))
      |> or_fail_with("Expected Replacing on the pool subject")
    }),
    it("a free member is Free", fn() {
      // Act
      let events = observe_checkout()

      // Assert
      events
      |> should
      |> be_ok()
      |> contain(Free(slot: 0))
      |> or_fail_with("Expected Free on the pool subject")
    }),
    it("a hold that waits is Waiting with the count", fn() {
      // Act
      let events = observe_wait()

      // Assert
      events
      |> should
      |> be_ok()
      |> contain(Waiting(count: 1))
      |> or_fail_with("Expected Waiting on the pool subject")
    }),
    it("a held member is Held", fn() {
      // Act
      let events = observe_checkout()

      // Assert
      events
      |> should
      |> be_ok()
      |> contain(Held(slot: 0))
      |> or_fail_with("Expected Held on the pool subject")
    }),
    it("a returned member is Returned", fn() {
      // Act
      let events = observe_checkout()

      // Assert
      events
      |> should
      |> be_ok()
      |> contain(Returned(slot: 0))
      |> or_fail_with("Expected Returned on the pool subject")
    }),
    it("a refused hold is Refused with the reason", fn() {
      // Act
      let events = observe_wait()

      // Assert
      events
      |> should
      |> be_ok()
      |> contain(Refused(error: without_query(NoConnection)))
      |> or_fail_with("Expected Refused on the pool subject")
    }),
    it("a pool that stops is Stopping", fn() {
      // Act
      let events = observe_checkout()

      // Assert
      events
      |> should
      |> be_ok()
      |> contain(Stopping)
      |> or_fail_with("Expected Stopping on the pool subject")
    }),
  ])
}

fn observe_checkout() {
  read_events(server_pools.config(first_driver_server.port), run_checkout)
}

fn run_checkout(connection) {
  one(query("SELECT 1"), single(int), connection) |> map_error(inspect)
}

fn observe_wait() {
  let settings =
    server_pools.config(first_driver_server.port) |> set_checkout_timeout(200)
  read_events(settings, run_second_checkout)
}

fn run_second_checkout(connection) {
  use second <- try(
    run_with_connection(connection, run: fn(_held) {
      one(query("SELECT 2"), single(int), connection)
    })
    |> map_error(inspect),
  )
  case second {
    Error(failure) -> Ok(failure)
    Ok(number) -> Error("Unexpected second checkout: " <> inspect(number))
  }
}

fn observe_login() {
  use endpoint <- try(start_silent_server())
  let settings =
    server_pools.config(endpoint)
    |> set_setup_timeout(100)
    |> set_checkout_timeout(500)
  read_events(settings, expect_failed_checkout)
}

fn expect_failed_checkout(connection) {
  case run_checkout(connection) {
    Error(reason) -> Ok(reason)
    Ok(number) -> Error("Unexpected query response: " <> inspect(number))
  }
}

fn observe_network(work) {
  use #(endpoint, proxy) <- try(start_proxy(first_driver_server.port))
  let settings =
    server_pools.config(endpoint)
    |> set_reconnect_delays(
      first_delay_milliseconds: 10,
      longest_delay_milliseconds: 25,
    )
    |> set_return_rollback_timeout(500)
    |> set_query_timeout(TimeoutAfter(milliseconds: 150))
    |> set_cancel_timeout(50)
  let outcome = read_events(settings, work(proxy, _))
  stop_proxy(proxy)
  outcome
}

fn read_events(settings, work) {
  let events = new_subject()
  use connection <- try(
    settings
    |> set_pool_size(1)
    |> set_pool_events(events)
    |> start_pool
    |> map_error(inspect),
  )
  let outcome = work(connection)
  stop_pool(connection)
  use _answer <- try(outcome)
  collect_events(events, [])
}

fn collect_events(events, seen) {
  case receive(events, 1000) {
    Ok(Stopping) -> Ok(reverse([Stopping, ..seen]))
    Ok(event) -> collect_events(events, [event, ..seen])
    Error(Nil) -> Error("Missing stop event after " <> inspect(reverse(seen)))
  }
}

fn close_session(proxy, _connection) {
  close_client(proxy)
  Ok(Nil)
}

fn observe_reconnect(disrupt) {
  use #(endpoint, proxy) <- try(start_proxy(first_driver_server.port))
  let events = new_subject()
  let settings =
    server_pools.config(endpoint)
    |> set_pool_size(1)
    |> set_reconnect_delays(
      first_delay_milliseconds: 10,
      longest_delay_milliseconds: 25,
    )
    |> set_pool_events(events)
    |> set_query_timeout(TimeoutAfter(milliseconds: 200))
    |> set_cancel_timeout(50)
  let outcome = await_reconnect(settings, proxy, events, disrupt)
  stop_proxy(proxy)
  outcome
}

fn await_reconnect(settings, proxy, events, disrupt) {
  use connection <- try(start_pool(settings) |> map_error(inspect))
  let observed = read_reconnected(proxy, events, connection, disrupt)
  stop_pool(connection)
  observed
}

fn read_reconnected(proxy, events, connection, disrupt) {
  use _answer <- try(run_checkout(connection))
  use Nil <- try(wait_for_return(events, False, 20))
  use _stopped <- try(disrupt(proxy, connection))
  use changes <- try(wait_for_reconnect(events, [], 20))
  use _answer <- try(run_checkout(connection))
  Ok(changes)
}

// Returning the result and releasing the session are distinct operations.
// Closing during the rollback would deliberately replace the member.
fn wait_for_return(events, returned, remaining) {
  case receive(events, 2000), returned {
    Ok(Returned(0)), False -> wait_for_return(events, True, remaining - 1)
    Ok(Free(0)), True -> Ok(Nil)
    Ok(_event), _ if remaining > 0 ->
      wait_for_return(events, returned, remaining - 1)
    other, _ ->
      Error(
        "Waiting for the returned session to become free: " <> inspect(other),
      )
  }
}

fn wait_for_reconnect(events, seen, remaining) {
  case receive(events, 2000), seen {
    Ok(Connected(_) as event), [Replacing(_), ..] ->
      Ok(reverse([event, ..seen]))
    Ok(Reconnected(_) as event), _ -> Ok(reverse([event, ..seen]))
    Ok(event), _ if remaining > 0 ->
      wait_for_reconnect(events, [event, ..seen], remaining - 1)
    other, _ -> Error("No reconnect after " <> inspect(#(reverse(seen), other)))
  }
}

fn delay_rollback(proxy, connection) {
  use kept <- try(
    run_with_connection(connection, run: begin_and_freeze(proxy, _))
    |> map_error(inspect),
  )
  use frozen <- try(kept)
  use _rollback <- try(next_kept(frozen))
  run_checkout(connection)
}

fn begin_and_freeze(proxy, held) {
  use Nil <- try(run_sql("BEGIN", held) |> map_error(inspect))
  Ok(freeze(proxy))
}

fn lose_query(proxy, connection) {
  let frozen = freeze(proxy)
  use failure <- try(expect_failed_checkout(connection))
  use _query <- try(next_kept(frozen))
  Ok(failure)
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
    it("a notice report keeps its message", fn() {
      // Arrange
      let notices = new_subject()

      // Act
      let actual_value =
        server_pools.config(first_driver_server.port)
        |> config.notices(notices)
        |> should
        |> run_on_started_pool(fn(connection) {
          run_sql(
            "DO $$ BEGIN RAISE NOTICE 'duplicate key value violates unique constraint' USING ERRCODE = '23505'; END $$",
            connection,
          )
        })

      // Assert
      actual_value
      |> be_ok()
      |> receive_message(notices, within: 5000)
      |> extract_notice_message()
      |> be_equal("duplicate key value violates unique constraint")
      |> or_fail_with("Expected the message of the report")
    }),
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
