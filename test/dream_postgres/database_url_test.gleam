//// `config_from_url`: the config of each form of a valid URL, the typed
//// fault of each URL that is not valid, and messages with no password.

import dream_errors.{Invalid}
import dream_postgres/config.{
  AuthorityFile, CheckAuthority, CheckAuthorityAndHost, NoCertificateCheck,
  SystemAuthorities, TlsOff, TlsPreferred, TlsRequired, database, default_config,
  get_connection_settings, host, password, port, set_pool_size, tls, user,
}
import dream_postgres/error.{
  DirectNegotiationNeedsRequiredTls, InvalidConfig, InvalidDatabaseUrl,
  InvalidPercentEncoding, InvalidUrlPort, MalformedBracketedHost, MissingScheme,
  MultipleHosts, ParameterGivenTwice, ParameterWithoutValue, PostgresError,
  RootCertificateNeedsCertificateCheck, SystemRootCertificateNeedsVerifyFull,
  UnixSocketHost, UnixSocketNotSupported, UnknownSslMode, UnknownSslNegotiation,
  UnsupportedParameter, UnsupportedScheme, UnsupportedSslMode, UrlDatabase,
  UrlHost, UrlParameters, UrlPassword, UrlUser,
}
import dream_postgres/url.{parse_database_url}
import dream_test/matchers.{be_equal, be_error, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import gleam/option.{None}
import matchers/be_config.{be_config}
import matchers/have_message.{have_message}
import matchers/not_contain_text.{not_contain_text}

/// The database URL tests, with no database.
pub fn tests() -> TestSuite {
  describe("config_from_url", [
    group("a valid URL gives its config", [
      it(
        "\"postgresql://ada:p%40ss%3Aword@db.example.com:6543/app?sslmode=verify-full\" gives its config",
        fn() {
          // Act
          let actual_value =
            parse_database_url(
              "postgresql://ada:p%40ss%3Aword@db.example.com:6543/app?sslmode=verify-full",
            )

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> be_config(
            default_config()
            |> host("db.example.com")
            |> database("app")
            |> port(6543)
            |> user("ada")
            |> password("p@ss:word"),
          )
          |> or_fail_with("Expected the config of the URL")
        },
      ),
      it("\"postgres://ada@db.example.com\" gives its config", fn() {
        // Act
        let actual_value = parse_database_url("postgres://ada@db.example.com")

        // Assert
        actual_value
        |> should
        |> be_ok()
        |> be_config(
          default_config()
          |> host("db.example.com")
          |> user("ada")
          |> database("ada"),
        )
        |> or_fail_with("Expected the config of the URL")
      }),
      it("\"postgres://ada:p@ss@db.example.com/app\" gives its config", fn() {
        // Act
        let actual_value =
          parse_database_url("postgres://ada:p@ss@db.example.com/app")

        // Assert
        actual_value
        |> should
        |> be_ok()
        |> be_config(
          default_config()
          |> host("db.example.com")
          |> database("app")
          |> user("ada")
          |> password("p@ss"),
        )
        |> or_fail_with("Expected the config of the URL")
      }),
      it("\"postgres://[2001:db8::1234]:6000/app\" gives its config", fn() {
        // Act
        let actual_value =
          parse_database_url("postgres://[2001:db8::1234]:6000/app")

        // Assert
        actual_value
        |> should
        |> be_ok()
        |> be_config(
          default_config()
          |> host("2001:db8::1234")
          |> port(6000)
          |> database("app"),
        )
        |> or_fail_with("Expected the config of the URL")
      }),
      it("\"postgres://[::1]/app\" gives its config", fn() {
        // Act
        let actual_value = parse_database_url("postgres://[::1]/app")

        // Assert
        actual_value
        |> should
        |> be_ok()
        |> be_config(default_config() |> host("::1") |> database("app"))
        |> or_fail_with("Expected the config of the URL")
      }),
      it("\"postgres://db.example.com:/app\" gives its config", fn() {
        // Act
        let actual_value = parse_database_url("postgres://db.example.com:/app")

        // Assert
        actual_value
        |> should
        |> be_ok()
        |> be_config(
          default_config() |> host("db.example.com") |> database("app"),
        )
        |> or_fail_with("Expected the config of the URL")
      }),
      it(
        "\"postgres://db.example.com/app?sslmode=disable\" gives its config",
        fn() {
          // Act
          let actual_value =
            parse_database_url("postgres://db.example.com/app?sslmode=disable")

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> be_config(
            default_config()
            |> host("db.example.com")
            |> database("app")
            |> tls(TlsOff),
          )
          |> or_fail_with("Expected the config of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?sslmode=prefer\" gives its config",
        fn() {
          // Act
          let actual_value =
            parse_database_url("postgres://db.example.com/app?sslmode=prefer")

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> be_config(
            default_config()
            |> host("db.example.com")
            |> database("app")
            |> tls(TlsPreferred),
          )
          |> or_fail_with("Expected the config of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?sslmode=require\" gives its config",
        fn() {
          // Act
          let actual_value =
            parse_database_url("postgres://db.example.com/app?sslmode=require")

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> be_config(
            default_config()
            |> host("db.example.com")
            |> database("app")
            |> tls(TlsRequired(check: NoCertificateCheck, direct: False)),
          )
          |> or_fail_with("Expected the config of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?sslmode=verify-ca\" gives its config",
        fn() {
          // Act
          let actual_value =
            parse_database_url(
              "postgres://db.example.com/app?sslmode=verify-ca",
            )

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> be_config(
            default_config()
            |> host("db.example.com")
            |> database("app")
            |> tls(TlsRequired(
              check: CheckAuthority(SystemAuthorities),
              direct: False,
            )),
          )
          |> or_fail_with("Expected the config of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?sslmode=verify-full\" gives its config",
        fn() {
          // Act
          let actual_value =
            parse_database_url(
              "postgres://db.example.com/app?sslmode=verify-full",
            )

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> be_config(
            default_config() |> host("db.example.com") |> database("app"),
          )
          |> or_fail_with("Expected the config of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?sslmode=require&sslrootcert=%2Fetc%2Fca.crt\" gives its config",
        fn() {
          // Act
          let actual_value =
            parse_database_url(
              "postgres://db.example.com/app?sslmode=require&sslrootcert=%2Fetc%2Fca.crt",
            )

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> be_config(
            default_config()
            |> host("db.example.com")
            |> database("app")
            |> tls(TlsRequired(
              check: CheckAuthority(AuthorityFile("/etc/ca.crt")),
              direct: False,
            )),
          )
          |> or_fail_with("Expected the config of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?sslmode=verify-ca&sslrootcert=/etc/ca.crt\" gives its config",
        fn() {
          // Act
          let actual_value =
            parse_database_url(
              "postgres://db.example.com/app?sslmode=verify-ca&sslrootcert=/etc/ca.crt",
            )

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> be_config(
            default_config()
            |> host("db.example.com")
            |> database("app")
            |> tls(TlsRequired(
              check: CheckAuthority(AuthorityFile("/etc/ca.crt")),
              direct: False,
            )),
          )
          |> or_fail_with("Expected the config of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?sslmode=verify-full&sslrootcert=/etc/ca.crt\" gives its config",
        fn() {
          // Act
          let actual_value =
            parse_database_url(
              "postgres://db.example.com/app?sslmode=verify-full&sslrootcert=/etc/ca.crt",
            )

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> be_config(
            default_config()
            |> host("db.example.com")
            |> database("app")
            |> tls(TlsRequired(
              check: CheckAuthorityAndHost(AuthorityFile("/etc/ca.crt")),
              direct: False,
            )),
          )
          |> or_fail_with("Expected the config of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?sslrootcert=/etc/ca.crt\" gives its config",
        fn() {
          // Act
          let actual_value =
            parse_database_url(
              "postgres://db.example.com/app?sslrootcert=/etc/ca.crt",
            )

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> be_config(
            default_config()
            |> host("db.example.com")
            |> database("app")
            |> tls(TlsRequired(
              check: CheckAuthorityAndHost(AuthorityFile("/etc/ca.crt")),
              direct: False,
            )),
          )
          |> or_fail_with("Expected the config of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?sslmode=verify-full&sslrootcert=system\" gives its config",
        fn() {
          // Act
          let actual_value =
            parse_database_url(
              "postgres://db.example.com/app?sslmode=verify-full&sslrootcert=system",
            )

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> be_config(
            default_config() |> host("db.example.com") |> database("app"),
          )
          |> or_fail_with("Expected the config of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?sslrootcert=system\" gives its config",
        fn() {
          // Act
          let actual_value =
            parse_database_url(
              "postgres://db.example.com/app?sslrootcert=system",
            )

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> be_config(
            default_config() |> host("db.example.com") |> database("app"),
          )
          |> or_fail_with("Expected the config of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?sslmode=require&sslnegotiation=direct\" gives its config",
        fn() {
          // Act
          let actual_value =
            parse_database_url(
              "postgres://db.example.com/app?sslmode=require&sslnegotiation=direct",
            )

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> be_config(
            default_config()
            |> host("db.example.com")
            |> database("app")
            |> tls(TlsRequired(check: NoCertificateCheck, direct: True)),
          )
          |> or_fail_with("Expected the config of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?sslnegotiation=postgres\" gives its config",
        fn() {
          // Act
          let actual_value =
            parse_database_url(
              "postgres://db.example.com/app?sslnegotiation=postgres",
            )

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> be_config(
            default_config() |> host("db.example.com") |> database("app"),
          )
          |> or_fail_with("Expected the config of the URL")
        },
      ),
    ]),
    group("the settings of a config can be read back", [
      it("gives back the host, port, database and user", fn() {
        // Arrange
        let config =
          default_config()
          |> host("db.example.com")
          |> port(6000)
          |> database("app")
          |> user("ada")

        // Act
        let settings = get_connection_settings(config)

        // Assert
        #(settings.host, settings.port, settings.database, settings.user)
        |> should
        |> be_equal(#("db.example.com", 6000, "app", "ada"))
        |> or_fail_with(
          "Expected the host, port, database and user that were set",
        )
      }),
      it("gives back the pool size", fn() {
        // Arrange
        let config = default_config() |> set_pool_size(12)

        // Act
        let settings = get_connection_settings(config)

        // Assert
        settings.pool_size
        |> should
        |> be_equal(12)
        |> or_fail_with("Expected the pool size 12")
      }),
      it("gives back the TLS setting", fn() {
        // Arrange
        let config = default_config() |> tls(TlsOff)

        // Act
        let settings = get_connection_settings(config)

        // Assert
        settings.tls
        |> should
        |> be_equal(TlsOff)
        |> or_fail_with("Expected TlsOff")
      }),
    ]),
    group("a URL that is not valid gives its typed fault", [
      it("\"db.example.com:5432/app\" is refused with its fault", fn() {
        // Act
        let actual_value = parse_database_url("db.example.com:5432/app")

        // Assert
        actual_value
        |> should
        |> be_error()
        |> be_equal(Invalid(
          "the config is not valid: the database URL is not valid: it does not start with postgres:// or postgresql://",
          PostgresError(
            query_name: None,
            sql: None,
            reason: InvalidConfig(InvalidDatabaseUrl(MissingScheme)),
          ),
        ))
        |> or_fail_with("Expected the fault of the URL")
      }),
      it("\"mysql://db.example.com/app\" is refused with its fault", fn() {
        // Act
        let actual_value = parse_database_url("mysql://db.example.com/app")

        // Assert
        actual_value
        |> should
        |> be_error()
        |> be_equal(Invalid(
          "the config is not valid: the database URL is not valid: the scheme mysql is not postgres or postgresql",
          PostgresError(
            query_name: None,
            sql: None,
            reason: InvalidConfig(
              InvalidDatabaseUrl(UnsupportedScheme(scheme: "mysql")),
            ),
          ),
        ))
        |> or_fail_with("Expected the fault of the URL")
      }),
      it(
        "\"postgres://one.example.com:5432,two.example.com:5432/app\" is refused with its fault",
        fn() {
          // Act
          let actual_value =
            parse_database_url(
              "postgres://one.example.com:5432,two.example.com:5432/app",
            )

          // Assert
          actual_value
          |> should
          |> be_error()
          |> be_equal(Invalid(
            "the config is not valid: the database URL is not valid: it names more than one host, and dream_postgres connects to one host",
            PostgresError(
              query_name: None,
              sql: None,
              reason: InvalidConfig(InvalidDatabaseUrl(MultipleHosts)),
            ),
          ))
          |> or_fail_with("Expected the fault of the URL")
        },
      ),
      it("\"postgres://[::1/app\" is refused with its fault", fn() {
        // Act
        let actual_value = parse_database_url("postgres://[::1/app")

        // Assert
        actual_value
        |> should
        |> be_error()
        |> be_equal(Invalid(
          "the config is not valid: the database URL is not valid: the host in square brackets has no closing bracket, or text after it that is not a port",
          PostgresError(
            query_name: None,
            sql: None,
            reason: InvalidConfig(InvalidDatabaseUrl(MalformedBracketedHost)),
          ),
        ))
        |> or_fail_with("Expected the fault of the URL")
      }),
      it("\"postgres://[::1]5432/app\" is refused with its fault", fn() {
        // Act
        let actual_value = parse_database_url("postgres://[::1]5432/app")

        // Assert
        actual_value
        |> should
        |> be_error()
        |> be_equal(Invalid(
          "the config is not valid: the database URL is not valid: the host in square brackets has no closing bracket, or text after it that is not a port",
          PostgresError(
            query_name: None,
            sql: None,
            reason: InvalidConfig(InvalidDatabaseUrl(MalformedBracketedHost)),
          ),
        ))
        |> or_fail_with("Expected the fault of the URL")
      }),
      it("\"postgres://[::1]:0/app\" is refused with its fault", fn() {
        // Act
        let actual_value = parse_database_url("postgres://[::1]:0/app")

        // Assert
        actual_value
        |> should
        |> be_error()
        |> be_equal(Invalid(
          "the config is not valid: the database URL is not valid: the port \"0\" is not a number in 1 to 65535",
          PostgresError(
            query_name: None,
            sql: None,
            reason: InvalidConfig(InvalidDatabaseUrl(InvalidUrlPort(port: "0"))),
          ),
        ))
        |> or_fail_with("Expected the fault of the URL")
      }),
      it("\"postgresql://\" is refused with its fault", fn() {
        // Act
        let actual_value = parse_database_url("postgresql://")

        // Assert
        actual_value
        |> should
        |> be_error()
        |> be_equal(Invalid(
          "the config is not valid: the database URL is not valid: it has no host, which libpq takes as the default Unix socket, and dream_postgres connects only over TCP",
          PostgresError(
            query_name: None,
            sql: None,
            reason: InvalidConfig(InvalidDatabaseUrl(UnixSocketNotSupported)),
          ),
        ))
        |> or_fail_with("Expected the fault of the URL")
      }),
      it("\"postgres://ada@/app\" is refused with its fault", fn() {
        // Act
        let actual_value = parse_database_url("postgres://ada@/app")

        // Assert
        actual_value
        |> should
        |> be_error()
        |> be_equal(Invalid(
          "the config is not valid: the database URL is not valid: it has no host, which libpq takes as the default Unix socket, and dream_postgres connects only over TCP",
          PostgresError(
            query_name: None,
            sql: None,
            reason: InvalidConfig(InvalidDatabaseUrl(UnixSocketNotSupported)),
          ),
        ))
        |> or_fail_with("Expected the fault of the URL")
      }),
      it(
        "\"postgres://%2Fvar%2Frun%2Fpostgresql/app\" is refused with its fault",
        fn() {
          // Act
          let actual_value =
            parse_database_url("postgres://%2Fvar%2Frun%2Fpostgresql/app")

          // Assert
          actual_value
          |> should
          |> be_error()
          |> be_equal(Invalid(
            "the config is not valid: the database URL is not valid: the host /var/run/postgresql is a Unix socket directory, and dream_postgres connects only over TCP",
            PostgresError(
              query_name: None,
              sql: None,
              reason: InvalidConfig(
                InvalidDatabaseUrl(UnixSocketHost(path: "/var/run/postgresql")),
              ),
            ),
          ))
          |> or_fail_with("Expected the fault of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com:65536/app\" is refused with its fault",
        fn() {
          // Act
          let actual_value =
            parse_database_url("postgres://db.example.com:65536/app")

          // Assert
          actual_value
          |> should
          |> be_error()
          |> be_equal(Invalid(
            "the config is not valid: the database URL is not valid: the port \"65536\" is not a number in 1 to 65535",
            PostgresError(
              query_name: None,
              sql: None,
              reason: InvalidConfig(
                InvalidDatabaseUrl(InvalidUrlPort(port: "65536")),
              ),
            ),
          ))
          |> or_fail_with("Expected the fault of the URL")
        },
      ),
      it("\"postgres://db.example.com:5x/app\" is refused with its fault", fn() {
        // Act
        let actual_value =
          parse_database_url("postgres://db.example.com:5x/app")

        // Assert
        actual_value
        |> should
        |> be_error()
        |> be_equal(Invalid(
          "the config is not valid: the database URL is not valid: the port \"5x\" is not a number in 1 to 65535",
          PostgresError(
            query_name: None,
            sql: None,
            reason: InvalidConfig(
              InvalidDatabaseUrl(InvalidUrlPort(port: "5x")),
            ),
          ),
        ))
        |> or_fail_with("Expected the fault of the URL")
      }),
      it(
        "\"postgres://db.example.com:05432/app\" is refused with its fault",
        fn() {
          // Act
          let actual_value =
            parse_database_url("postgres://db.example.com:05432/app")

          // Assert
          actual_value
          |> should
          |> be_error()
          |> be_equal(Invalid(
            "the config is not valid: the database URL is not valid: the port \"05432\" is not a number in 1 to 65535",
            PostgresError(
              query_name: None,
              sql: None,
              reason: InvalidConfig(
                InvalidDatabaseUrl(InvalidUrlPort(port: "05432")),
              ),
            ),
          ))
          |> or_fail_with("Expected the fault of the URL")
        },
      ),
      it(
        "\"postgres://%zz@db.example.com/app\" is refused with its fault",
        fn() {
          // Act
          let actual_value =
            parse_database_url("postgres://%zz@db.example.com/app")

          // Assert
          actual_value
          |> should
          |> be_error()
          |> be_equal(Invalid(
            "the config is not valid: the database URL is not valid: the user has a % that is not followed by two hex digits, or is not UTF-8",
            PostgresError(
              query_name: None,
              sql: None,
              reason: InvalidConfig(
                InvalidDatabaseUrl(InvalidPercentEncoding(part: UrlUser)),
              ),
            ),
          ))
          |> or_fail_with("Expected the fault of the URL")
        },
      ),
      it(
        "\"postgres://ada:hunter2%zz@db.example.com/app\" is refused with its fault",
        fn() {
          // Act
          let actual_value =
            parse_database_url("postgres://ada:hunter2%zz@db.example.com/app")

          // Assert
          actual_value
          |> should
          |> be_error()
          |> be_equal(Invalid(
            "the config is not valid: the database URL is not valid: the password has a % that is not followed by two hex digits, or is not UTF-8",
            PostgresError(
              query_name: None,
              sql: None,
              reason: InvalidConfig(
                InvalidDatabaseUrl(InvalidPercentEncoding(part: UrlPassword)),
              ),
            ),
          ))
          |> or_fail_with("Expected the fault of the URL")
        },
      ),
      it("\"postgres://db%zz.example.com/app\" is refused with its fault", fn() {
        // Act
        let actual_value =
          parse_database_url("postgres://db%zz.example.com/app")

        // Assert
        actual_value
        |> should
        |> be_error()
        |> be_equal(Invalid(
          "the config is not valid: the database URL is not valid: the host has a % that is not followed by two hex digits, or is not UTF-8",
          PostgresError(
            query_name: None,
            sql: None,
            reason: InvalidConfig(
              InvalidDatabaseUrl(InvalidPercentEncoding(part: UrlHost)),
            ),
          ),
        ))
        |> or_fail_with("Expected the fault of the URL")
      }),
      it("\"postgres://db.example.com/%FF\" is refused with its fault", fn() {
        // Act
        let actual_value = parse_database_url("postgres://db.example.com/%FF")

        // Assert
        actual_value
        |> should
        |> be_error()
        |> be_equal(Invalid(
          "the config is not valid: the database URL is not valid: the database has a % that is not followed by two hex digits, or is not UTF-8",
          PostgresError(
            query_name: None,
            sql: None,
            reason: InvalidConfig(
              InvalidDatabaseUrl(InvalidPercentEncoding(part: UrlDatabase)),
            ),
          ),
        ))
        |> or_fail_with("Expected the fault of the URL")
      }),
      it(
        "\"postgres://db.example.com/app?sslmode=%zz\" is refused with its fault",
        fn() {
          // Act
          let actual_value =
            parse_database_url("postgres://db.example.com/app?sslmode=%zz")

          // Assert
          actual_value
          |> should
          |> be_error()
          |> be_equal(Invalid(
            "the config is not valid: the database URL is not valid: the query has a % that is not followed by two hex digits, or is not UTF-8",
            PostgresError(
              query_name: None,
              sql: None,
              reason: InvalidConfig(
                InvalidDatabaseUrl(InvalidPercentEncoding(part: UrlParameters)),
              ),
            ),
          ))
          |> or_fail_with("Expected the fault of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?sslmode\" is refused with its fault",
        fn() {
          // Act
          let actual_value =
            parse_database_url("postgres://db.example.com/app?sslmode")

          // Assert
          actual_value
          |> should
          |> be_error()
          |> be_equal(Invalid(
            "the config is not valid: the database URL is not valid: the parameter \"sslmode\" has no value",
            PostgresError(
              query_name: None,
              sql: None,
              reason: InvalidConfig(
                InvalidDatabaseUrl(ParameterWithoutValue(name: "sslmode")),
              ),
            ),
          ))
          |> or_fail_with("Expected the fault of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?connect_timeout=10\" is refused with its fault",
        fn() {
          // Act
          let actual_value =
            parse_database_url(
              "postgres://db.example.com/app?connect_timeout=10",
            )

          // Assert
          actual_value
          |> should
          |> be_error()
          |> be_equal(Invalid(
            "the config is not valid: the database URL is not valid: the parameter connect_timeout is not supported by dream_postgres",
            PostgresError(
              query_name: None,
              sql: None,
              reason: InvalidConfig(
                InvalidDatabaseUrl(UnsupportedParameter(name: "connect_timeout")),
              ),
            ),
          ))
          |> or_fail_with("Expected the fault of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?application_name=app\" is refused with its fault",
        fn() {
          // Act
          let actual_value =
            parse_database_url(
              "postgres://db.example.com/app?application_name=app",
            )

          // Assert
          actual_value
          |> should
          |> be_error()
          |> be_equal(Invalid(
            "the config is not valid: the database URL is not valid: the parameter application_name is not supported by dream_postgres",
            PostgresError(
              query_name: None,
              sql: None,
              reason: InvalidConfig(
                InvalidDatabaseUrl(UnsupportedParameter(
                  name: "application_name",
                )),
              ),
            ),
          ))
          |> or_fail_with("Expected the fault of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?sslmode=require&sslmode=disable\" is refused with its fault",
        fn() {
          // Act
          let actual_value =
            parse_database_url(
              "postgres://db.example.com/app?sslmode=require&sslmode=disable",
            )

          // Assert
          actual_value
          |> should
          |> be_error()
          |> be_equal(Invalid(
            "the config is not valid: the database URL is not valid: the parameter sslmode is given more than one time",
            PostgresError(
              query_name: None,
              sql: None,
              reason: InvalidConfig(
                InvalidDatabaseUrl(ParameterGivenTwice(name: "sslmode")),
              ),
            ),
          ))
          |> or_fail_with("Expected the fault of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?sslmode=verify\" is refused with its fault",
        fn() {
          // Act
          let actual_value =
            parse_database_url("postgres://db.example.com/app?sslmode=verify")

          // Assert
          actual_value
          |> should
          |> be_error()
          |> be_equal(Invalid(
            "the config is not valid: the database URL is not valid: the sslmode verify is not disable, prefer, require, verify-ca or verify-full",
            PostgresError(
              query_name: None,
              sql: None,
              reason: InvalidConfig(
                InvalidDatabaseUrl(UnknownSslMode(mode: "verify")),
              ),
            ),
          ))
          |> or_fail_with("Expected the fault of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?sslmode=allow\" is refused with its fault",
        fn() {
          // Act
          let actual_value =
            parse_database_url("postgres://db.example.com/app?sslmode=allow")

          // Assert
          actual_value
          |> should
          |> be_error()
          |> be_equal(Invalid(
            "the config is not valid: the database URL is not valid: the sslmode allow is not supported: use prefer or require",
            PostgresError(
              query_name: None,
              sql: None,
              reason: InvalidConfig(
                InvalidDatabaseUrl(UnsupportedSslMode(mode: "allow")),
              ),
            ),
          ))
          |> or_fail_with("Expected the fault of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?sslnegotiation=fast\" is refused with its fault",
        fn() {
          // Act
          let actual_value =
            parse_database_url(
              "postgres://db.example.com/app?sslnegotiation=fast",
            )

          // Assert
          actual_value
          |> should
          |> be_error()
          |> be_equal(Invalid(
            "the config is not valid: the database URL is not valid: the sslnegotiation fast is not postgres or direct",
            PostgresError(
              query_name: None,
              sql: None,
              reason: InvalidConfig(
                InvalidDatabaseUrl(UnknownSslNegotiation(negotiation: "fast")),
              ),
            ),
          ))
          |> or_fail_with("Expected the fault of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?sslmode=disable&sslnegotiation=direct\" is refused with its fault",
        fn() {
          // Act
          let actual_value =
            parse_database_url(
              "postgres://db.example.com/app?sslmode=disable&sslnegotiation=direct",
            )

          // Assert
          actual_value
          |> should
          |> be_error()
          |> be_equal(Invalid(
            "the config is not valid: the database URL is not valid: sslnegotiation=direct needs the sslmode require, verify-ca or verify-full, not disable",
            PostgresError(
              query_name: None,
              sql: None,
              reason: InvalidConfig(
                InvalidDatabaseUrl(DirectNegotiationNeedsRequiredTls(
                  mode: "disable",
                )),
              ),
            ),
          ))
          |> or_fail_with("Expected the fault of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?sslmode=prefer&sslnegotiation=direct\" is refused with its fault",
        fn() {
          // Act
          let actual_value =
            parse_database_url(
              "postgres://db.example.com/app?sslmode=prefer&sslnegotiation=direct",
            )

          // Assert
          actual_value
          |> should
          |> be_error()
          |> be_equal(Invalid(
            "the config is not valid: the database URL is not valid: sslnegotiation=direct needs the sslmode require, verify-ca or verify-full, not prefer",
            PostgresError(
              query_name: None,
              sql: None,
              reason: InvalidConfig(
                InvalidDatabaseUrl(DirectNegotiationNeedsRequiredTls(
                  mode: "prefer",
                )),
              ),
            ),
          ))
          |> or_fail_with("Expected the fault of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?sslmode=disable&sslrootcert=/etc/ca.crt\" is refused with its fault",
        fn() {
          // Act
          let actual_value =
            parse_database_url(
              "postgres://db.example.com/app?sslmode=disable&sslrootcert=/etc/ca.crt",
            )

          // Assert
          actual_value
          |> should
          |> be_error()
          |> be_equal(Invalid(
            "the config is not valid: the database URL is not valid: an sslrootcert file needs the sslmode require, verify-ca or verify-full, not disable",
            PostgresError(
              query_name: None,
              sql: None,
              reason: InvalidConfig(
                InvalidDatabaseUrl(RootCertificateNeedsCertificateCheck(
                  mode: "disable",
                )),
              ),
            ),
          ))
          |> or_fail_with("Expected the fault of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?sslmode=prefer&sslrootcert=/etc/ca.crt\" is refused with its fault",
        fn() {
          // Act
          let actual_value =
            parse_database_url(
              "postgres://db.example.com/app?sslmode=prefer&sslrootcert=/etc/ca.crt",
            )

          // Assert
          actual_value
          |> should
          |> be_error()
          |> be_equal(Invalid(
            "the config is not valid: the database URL is not valid: an sslrootcert file needs the sslmode require, verify-ca or verify-full, not prefer",
            PostgresError(
              query_name: None,
              sql: None,
              reason: InvalidConfig(
                InvalidDatabaseUrl(RootCertificateNeedsCertificateCheck(
                  mode: "prefer",
                )),
              ),
            ),
          ))
          |> or_fail_with("Expected the fault of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?sslmode=disable&sslrootcert=system\" is refused with its fault",
        fn() {
          // Act
          let actual_value =
            parse_database_url(
              "postgres://db.example.com/app?sslmode=disable&sslrootcert=system",
            )

          // Assert
          actual_value
          |> should
          |> be_error()
          |> be_equal(Invalid(
            "the config is not valid: the database URL is not valid: sslrootcert=system needs the sslmode verify-full, not disable",
            PostgresError(
              query_name: None,
              sql: None,
              reason: InvalidConfig(
                InvalidDatabaseUrl(SystemRootCertificateNeedsVerifyFull(
                  mode: "disable",
                )),
              ),
            ),
          ))
          |> or_fail_with("Expected the fault of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?sslmode=prefer&sslrootcert=system\" is refused with its fault",
        fn() {
          // Act
          let actual_value =
            parse_database_url(
              "postgres://db.example.com/app?sslmode=prefer&sslrootcert=system",
            )

          // Assert
          actual_value
          |> should
          |> be_error()
          |> be_equal(Invalid(
            "the config is not valid: the database URL is not valid: sslrootcert=system needs the sslmode verify-full, not prefer",
            PostgresError(
              query_name: None,
              sql: None,
              reason: InvalidConfig(
                InvalidDatabaseUrl(SystemRootCertificateNeedsVerifyFull(
                  mode: "prefer",
                )),
              ),
            ),
          ))
          |> or_fail_with("Expected the fault of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?sslmode=require&sslrootcert=system\" is refused with its fault",
        fn() {
          // Act
          let actual_value =
            parse_database_url(
              "postgres://db.example.com/app?sslmode=require&sslrootcert=system",
            )

          // Assert
          actual_value
          |> should
          |> be_error()
          |> be_equal(Invalid(
            "the config is not valid: the database URL is not valid: sslrootcert=system needs the sslmode verify-full, not require",
            PostgresError(
              query_name: None,
              sql: None,
              reason: InvalidConfig(
                InvalidDatabaseUrl(SystemRootCertificateNeedsVerifyFull(
                  mode: "require",
                )),
              ),
            ),
          ))
          |> or_fail_with("Expected the fault of the URL")
        },
      ),
      it(
        "\"postgres://db.example.com/app?sslmode=verify-ca&sslrootcert=system\" is refused with its fault",
        fn() {
          // Act
          let actual_value =
            parse_database_url(
              "postgres://db.example.com/app?sslmode=verify-ca&sslrootcert=system",
            )

          // Assert
          actual_value
          |> should
          |> be_error()
          |> be_equal(Invalid(
            "the config is not valid: the database URL is not valid: sslrootcert=system needs the sslmode verify-full, not verify-ca",
            PostgresError(
              query_name: None,
              sql: None,
              reason: InvalidConfig(
                InvalidDatabaseUrl(SystemRootCertificateNeedsVerifyFull(
                  mode: "verify-ca",
                )),
              ),
            ),
          ))
          |> or_fail_with("Expected the fault of the URL")
        },
      ),
    ]),
    it("the message of a fault holds no password", fn() {
      // Act
      let actual_value =
        parse_database_url("postgres://ada:hunter2@db.example.com:0/app")

      // Assert
      actual_value
      |> should
      |> be_error()
      |> have_message()
      |> not_contain_text("hunter2")
      |> or_fail_with("Expected no password in the message")
    }),
  ])
}
