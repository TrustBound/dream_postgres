//// Tests of the snippet files that the copy, listen and notify, tracing,
//// interceptors, recorded queries, boot check and upgrade guides show,
//// and of the snippet files of the doc comments in `src`.
////
//// The tests with a database run on PostgreSQL 16, and the second
//// listener test on PostgreSQL 17, so that the two listeners of the
//// channel `jobs` never get each other's notifications.

import dream_postgres/codec.{int}
import dream_postgres/config.{
  type PoolEvent, type ServerNotice, Connected, set_pool_size,
}
import dream_postgres/copy.{run_copy_from}
import dream_postgres/error.{Server, format_error}
import dream_postgres/listener.{
  type ListenMessage, create_listener_name, named_listener, stop_listener,
}
import dream_postgres/pool.{create_pool_name, run_with_connection}
import dream_postgres/query.{affected, named, one, parameter, query, run_sql}
import dream_postgres/range.{Exclusive, Inclusive, Range}
import dream_postgres/recorder.{Passthrough, Playback, start_recorder}
import dream_postgres/recording.{format_recording}
import dream_postgres/row.{single}
import dream_postgres/sql_state.{UniqueViolation}
import dream_postgres/table.{table}
import dream_test/context.{setup}
import dream_test/matchers.{
  be_equal, be_error, be_ok, be_true, contain, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit
import dream_test/unit_context.{before_all, describe, group, it}
import dream_uuid.{to_string}
import driver/listener_gate.{open_gate}
import driver/test_tracer.{install_test_tracer, record_spans_here, spans_now}
import fixtures/listen_messages.{receive_messages}
import fixtures/no_database
import fixtures/recorded_scenarios.{normalized}
import fixtures/recording_paths.{unique}
import fixtures/server_error.{with_sql_state}
import fixtures/server_pools.{choose_version, start, stop}
import fixtures/server_versions.{all, group_name}
import gleam/erlang/process.{
  type Subject, new_subject, receive, selector_receive,
}
import gleam/list.{wrap}
import gleam/option.{None, Some}
import gleam/result.{is_ok, map_error, try}
import gleam/string.{inspect}
import gleam/time/calendar.{Date, January}
import matchers/describe_each_error.{describe_each_error}
import matchers/extract_notice_message.{extract_notice_message}
import matchers/extract_span_attributes.{extract_span_attributes}
import matchers/extract_span_names.{extract_span_names}
import matchers/have_kind_name.{have_kind_name}
import matchers/receive_message.{receive_message}
import matchers/run_and_stop_pool.{run_and_stop_pool}
import matchers/run_and_stop_supervisor.{run_and_stop_supervisor}
import matchers/run_in_rolled_back_transaction.{run_in_rolled_back_transaction}
import matchers/run_on_pool.{run_on_pool}
import matchers/run_with_supervised_listener.{run_with_supervised_listener}
import matchers/run_with_temporary_table.{run_with_temporary_table}
import matchers/stop_pool.{stop_pool}
import simplifile.{copy_file, create_directory_all, read, read_bits}
import snippets/address_codec.{Address, address_codec}
import snippets/answer_three_updates.{answer_three_updates}
import snippets/answer_user_export.{answer_user_export}
import snippets/answer_user_seven.{answer_user_seven}
import snippets/answer_with_two_posts.{answer_with_two_posts}
import snippets/booking_period_codec.{booking_period_codec}
import snippets/check_database.{check_database}
import snippets/copy_users.{User, load_users, user_fields}
import snippets/count_copied_rows.{count_copied_rows}
import snippets/count_invoices.{count_invoices}
import snippets/create_api_key.{create_api_key}
import snippets/empty_recording_text.{empty_recording_text}
import snippets/existing_post_ids.{existing_post_ids}
import snippets/export_users.{export_users}
import snippets/job_events.{JobMessage, ListenerEnded, job_events}
import snippets/list_titles.{list_titles}
import snippets/listen_by_name.{listen_by_name}
import snippets/listen_for_jobs.{listen_for_jobs}
import snippets/load_invoice_totals.{load_invoice_totals}
import snippets/ltree_codec.{Path, ltree_codec}
import snippets/mood_codec.{Sad, mood_codec}
import snippets/named_query.{find_user_id}
import snippets/next_job.{next_job}
import snippets/posts.{Post, create}
import snippets/read_recording.{read_recording}
import snippets/refuse_audit_copies.{refuse_audit_copies}
import snippets/refuse_deletes.{refuse_deletes}
import snippets/replay_server_error.{replay_server_error}
import snippets/run_create_api_key.{run_create_api_key}
import snippets/scores_codec.{scores_codec}
import snippets/signup_errors.{MissingField, signup_error}
import snippets/simulate_deadlock.{simulate_deadlock}
import snippets/simulate_lost_connection.{simulate_lost_connection}
import snippets/simulate_timeout.{simulate_timeout}
import snippets/start_api_key_recorder.{start_api_key_recorder}
import snippets/start_app_pool.{start_app_pool}
import snippets/start_app_supervisor.{start_app_supervisor}
import snippets/start_listener_supervisor.{start_listener_supervisor}
import snippets/start_pool_on.{start_pool_on}
import snippets/start_pool_with_events.{start_pool_with_events}
import snippets/start_pool_with_notices.{start_pool_with_notices}
import snippets/start_pool_with_private_authority.{
  start_pool_with_private_authority,
}
import snippets/start_pool_without_statement_cache.{
  start_pool_without_statement_cache,
}
import snippets/start_sql_only_recorder.{start_sql_only_recorder}
import snippets/start_tagged_pool.{start_tagged_pool}
import snippets/stop_listening.{stop_listening}
import snippets/sum_of_totals.{sum_of_totals}
import snippets/tagged_query.{current_sql}
import snippets/unnamed_query.{count_users}
import snippets/upgrade_connect_database.{connect_database}
import snippets/upgrade_create_user.{create_user, created_response}
import snippets/upgrade_find_user.{find_user}
import snippets/upgrade_show_user.{Response, show_user_response}
import snippets/user_report.{user_report}
import snippets/with_api_keys_table.{with_api_keys_table}

/// The port of the PostgreSQL 16 test server.
const port_16 = 5441

/// The snippets that need a database.
pub fn tests() -> TestSuite {
  describe(
    "the snippets of the guides and doc comments",
    setup(start, teardown: stop),
    [
      group("PostgreSQL 16", [
        before_all(choose_version(16)),
        it("posts.gleam create stores a post", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_temporary_table(
              "posts",
              "(id serial, user_id int4, title text)",
              create(7, "Hello", _),
            )

          // Assert
          actual_value
          |> be_ok()
          |> be_equal(Post(id: 1, user_id: 7, title: "Hello"))
          |> or_fail_with("Expected the new post")
        }),
        it(
          "existing_post_ids.gleam existing_post_ids reads an array parameter",
          fn(pools) {
            // Act
            let actual_value =
              pools
              |> should
              |> run_with_temporary_table(
                "posts",
                "(id serial, user_id int4, title text)",
                fn(held) {
                  use _first <- try(create(7, "First", held))
                  use _second <- try(create(7, "Second", held))
                  existing_post_ids([1, 2, 5], held)
                },
              )

            // Assert
            actual_value
            |> be_ok()
            |> be_equal([1, 2])
            |> or_fail_with("Expected the ids 1 and 2")
          },
        ),
        it("tagged_query.gleam puts the tag in front of the SQL", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(current_sql)

          // Assert
          actual_value
          |> be_ok()
          |> be_equal("/* billing */ SELECT current_query()")
          |> or_fail_with("Expected the tagged SQL")
        }),
        it("start_tagged_pool.gleam tags each query", fn(_pools) {
          // Act
          let actual_value = start_tagged_pool(server_pools.config(port_16))

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> run_and_stop_pool(fn(pool) {
            query("SELECT current_query()") |> one(single(codec.text), pool)
          })
          |> be_ok()
          |> be_equal("/* billing */ SELECT current_query()")
          |> or_fail_with("Expected the tagged SQL")
        }),
        it("start_app_pool.gleam starts a pool", fn(_pools) {
          // Act
          let actual_value = start_app_pool("secret")

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> stop_pool()
          |> be_equal(Nil)
          |> or_fail_with("Expected the pool to start")
        }),
        it("start_pool_on.gleam starts a pool", fn(_pools) {
          // Act
          let actual_value = start_pool_on("localhost")

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> stop_pool()
          |> be_equal(Nil)
          |> or_fail_with("Expected the pool to start")
        }),
        it("start_pool_with_private_authority.gleam starts a pool", fn(_pools) {
          // Act
          let actual_value = start_pool_with_private_authority("localhost")

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> stop_pool()
          |> be_equal(Nil)
          |> or_fail_with("Expected the pool to start")
        }),
        it("start_pool_without_statement_cache.gleam runs queries", fn(_pools) {
          // Act
          let actual_value =
            start_pool_without_statement_cache(server_pools.config(port_16))

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> run_and_stop_pool(fn(pool) {
            query("SELECT 1") |> one(single(int), pool)
          })
          |> be_ok()
          |> be_equal(1)
          |> or_fail_with("Expected 1")
        }),
        it("start_pool_with_notices.gleam sends notices", fn(_pools) {
          // Arrange
          let notices: Subject(ServerNotice(String)) = new_subject()

          // Act
          let actual_value =
            start_pool_with_notices(server_pools.config(port_16), notices)

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> run_and_stop_pool(run_sql(
            "DO $$ BEGIN RAISE NOTICE 'hello'; END $$",
            _,
          ))
          |> receive_message(notices, within: 5000)
          |> extract_notice_message()
          |> be_equal("hello")
          |> or_fail_with("Expected the notice hello")
        }),
        it("start_pool_with_events.gleam sends events", fn(_pools) {
          // Arrange
          let events: Subject(PoolEvent) = new_subject()

          // Act
          let actual_value =
            start_pool_with_events(
              server_pools.config(port_16) |> set_pool_size(1),
              events,
            )

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> run_and_stop_pool(fn(_pool) { receive(events, 5000) })
          |> be_ok()
          |> be_equal(Connected(slot: 0))
          |> or_fail_with("Expected the connect of slot 0 first")
        }),
        it("check_database.gleam passes on the schema", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_temporary_table(
              "users",
              "(id int4, email text)",
              check_database,
            )

          // Assert
          actual_value
          |> be_ok()
          |> be_equal(Nil)
          |> or_fail_with("Expected every query to fit the table")
        }),
        it(
          "copy_users.gleam and export_users.gleam load and export users",
          fn(pools) {
            // Arrange
            let users = [User(1, Some("ada@example.com")), User(2, None)]

            // Act
            let actual_value =
              pools
              |> should
              |> run_with_temporary_table(
                "users",
                "(id int4, email text)",
                fn(held) {
                  use stored <- try(load_users(users, held))
                  use exported <- try(export_users(held))
                  Ok(#(stored, exported))
                },
              )

            // Assert
            actual_value
            |> be_ok()
            |> be_equal(#(2, users))
            |> or_fail_with("Expected the two users stored and read back")
          },
        ),
        it(
          "load_invoice_totals, sum_of_totals and count_invoices load, sum and count invoices",
          fn(pools) {
            // Act
            let actual_value =
              pools
              |> should
              |> run_in_rolled_back_transaction(fn(held) {
                use Nil <- try(run_sql(
                  "CREATE SCHEMA billing; CREATE TABLE billing.invoices (total int4)",
                  held,
                ))
                use stored <- try(load_invoice_totals([10, 20, 30], held))
                use sum <- try(sum_of_totals(held))
                use Nil <- try(run_sql(
                  "INSERT INTO billing.invoices VALUES (NULL)",
                  held,
                ))
                use count <- try(count_invoices(held))
                Ok(#(stored, sum, count))
              })

            // Assert
            actual_value
            |> be_ok()
            |> be_equal(#(3, 60, 4))
            |> or_fail_with("Expected 3 stored, a sum of 60 and 4 invoices")
          },
        ),
        it("signup_errors.gleam names the column of a NOT NULL", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_temporary_table(
              "signups",
              "(email text NOT NULL)",
              fn(held) {
                query("INSERT INTO signups (email) VALUES (NULL)")
                |> affected(held)
                |> map_error(signup_error)
              },
            )

          // Assert
          actual_value
          |> be_error()
          |> be_equal(MissingField("email"))
          |> or_fail_with("Expected the missing email")
        }),
        it("user_report.gleam counts the users", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_temporary_table("users", "(id int4)", fn(held) {
              use Nil <- try(run_sql("INSERT INTO users VALUES (1), (2)", held))
              user_report(held)
            })

          // Assert
          actual_value
          |> be_ok()
          |> be_equal(2)
          |> or_fail_with("Expected 2 users")
        }),
        it("the codec snippets read and write each value", fn(pools) {
          // Arrange
          let period =
            Range(
              Inclusive(Date(2026, January, 5)),
              Exclusive(Date(2026, January, 9)),
            )

          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(
              run_with_connection(_, run: fn(held) {
                use Nil <- try(run_sql(
                  "CREATE TYPE pg_temp.mood AS ENUM ('happy', 'sad');
CREATE TYPE pg_temp.address AS (street text, city text)",
                  held,
                ))
                use scores <- try(
                  query("SELECT $1::int4[]")
                  |> parameter(scores_codec(), [Some(1), None])
                  |> one(single(scores_codec()), held),
                )
                use booking <- try(
                  query("SELECT $1::daterange")
                  |> parameter(booking_period_codec(), period)
                  |> one(single(booking_period_codec()), held),
                )
                use mood <- try(
                  query("SELECT 'sad'::mood")
                  |> one(single(mood_codec()), held),
                )
                use path <- try(
                  query("SELECT $1::ltree")
                  |> parameter(ltree_codec(), Path(["top", "science"]))
                  |> one(single(ltree_codec()), held),
                )
                use address <- try(
                  query("SELECT ROW('1 Main St', NULL)::address")
                  |> one(single(address_codec()), held),
                )
                Ok(#(scores, booking, mood, path, address))
              }),
            )

          // Assert
          actual_value
          |> be_ok()
          |> be_ok()
          |> be_equal(#(
            [Some(1), None],
            period,
            Sad,
            Path(["top", "science"]),
            Address(street: "1 Main St", city: None),
          ))
          |> or_fail_with("Expected each value back")
        }),
        it("listen_for_jobs.gleam gets the payload of a job", fn(pools) {
          // Arrange
          let jobs: Subject(ListenMessage) = new_subject()

          // Act
          let actual_value =
            pools
            |> should
            |> run_on_pool(fn(pool) {
              use #(listener, subscription) <- try(listen_for_jobs(
                server_pools.config(port_16),
                jobs,
              ))
              use Nil <- try(run_sql("NOTIFY jobs, 'build-42'", pool))
              let job = next_job(jobs)
              use Nil <- try(stop_listening(listener, subscription))
              Ok(job)
            })

          // Assert
          actual_value
          |> be_ok()
          |> be_equal(Ok("build-42"))
          |> or_fail_with("Expected the payload build-42")
        }),
        it("named_query.gleam names the span of a named query", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_temporary_table(
              "users",
              "(id int4, email text)",
              fn(held) {
                install_test_tracer()
                record_spans_here()
                let _found = find_user_id("ada@example.com", held)
                spans_now()
              },
            )

          // Assert
          actual_value
          |> extract_span_names()
          |> be_equal(["user.find_by_email", "user.find_by_email"])
          |> or_fail_with("Expected the spans named after the query")
        }),
        it("named_query.gleam records no parameter value", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_temporary_table(
              "users",
              "(id int4, email text)",
              fn(held) {
                install_test_tracer()
                record_spans_here()
                let _found = find_user_id("ada@example.com", held)
                spans_now()
              },
            )

          // Assert
          actual_value
          |> extract_span_attributes()
          |> be_equal([
            #("db.namespace", "dream_test"),
            #("db.query.summary", "user.find_by_email"),
            #("db.query.text", "SELECT id FROM users WHERE email = $1"),
            #("db.system.name", "postgresql"),
            #("server.address", "localhost"),
            #("server.port", "5441"),
            #("db.namespace", "dream_test"),
            #("db.operation.name", "SELECT"),
            #("db.query.summary", "user.find_by_email"),
            #("db.query.text", "SELECT id FROM users WHERE email = $1"),
            #("db.system.name", "postgresql"),
            #("server.address", "localhost"),
            #("server.port", "5441"),
          ])
          |> or_fail_with("Expected the attributes of the spans")
        }),
        it(
          "unnamed_query.gleam names an unnamed span by its operation",
          fn(pools) {
            // Act
            let actual_value =
              pools
              |> should
              |> run_with_temporary_table("users", "(id int4)", fn(held) {
                install_test_tracer()
                record_spans_here()
                let _counted = count_users(held)
                spans_now()
              })

            // Assert
            actual_value
            |> extract_span_names()
            |> be_equal(["dream_test", "SELECT dream_test"])
            |> or_fail_with("Expected the span named after the operation")
          },
        ),
        it(
          "run_create_api_key.gleam plays back the recording of the repository",
          fn(_pools) {
            // Act
            let created = {
              use test_recorder <- try(start_api_key_recorder(Playback))
              run_create_api_key(server_pools.config(1), test_recorder, 7)
            }

            // Assert
            created
            |> result.map(fn(api_key) { to_string(api_key.id) })
            |> should
            |> be_ok()
            |> be_equal("deadbeef-dead-4eef-8ead-beef00000001")
            |> or_fail_with("Expected the placeholder of the recorded UUID")
          },
        ),
        it(
          "start_app_supervisor.gleam plays back under a supervisor through the pool name",
          fn(_pools) {
            // Arrange
            let pool_name = create_pool_name("played_app_pool")
            let path =
              unique(in: "build/snippet_recordings", name: "api_key_create")
            let copied =
              create_directory_all("build/snippet_recordings")
              |> try(fn(_made) {
                copy_file("test/recordings/api_key_create.json", path)
              })
              |> map_error(inspect)

            // Act
            let actual_value =
              copied
              |> try(fn(_copied) {
                recorder.recorder(file: path)
                |> normalized
                |> start_recorder
                |> map_error(format_error)
              })
              |> try(start_app_supervisor(server_pools.config(1), _, pool_name))

            // Assert
            actual_value
            |> should
            |> be_ok()
            |> run_and_stop_supervisor(fn(_supervisor) {
              with_api_keys_table(
                pool.create_named_connection(pool_name),
                run: create_api_key(7, "s3cret", _),
              )
              |> result.map(fn(api_key) { to_string(api_key.id) })
            })
            |> be_ok()
            |> be_equal("deadbeef-dead-4eef-8ead-beef00000001")
            |> or_fail_with("Expected the recorded key through the pool name")
          },
        ),
        it(
          "start_sql_only_recorder.gleam starts a recorder that matches on the SQL only",
          fn(_pools) {
            // Act
            let actual_value = start_sql_only_recorder(Passthrough)

            // Assert
            actual_value
            |> should
            |> be_ok()
            |> or_fail_with("Expected the recorder to start")
          },
        ),
        it("start_listener_supervisor.gleam names the listener", fn(_pools) {
          // Arrange
          let notifications = create_listener_name("snippet_listener")
          let jobs: Subject(ListenMessage) = new_subject()

          // Act
          let actual_value =
            start_listener_supervisor(
              server_pools.config(port_16),
              notifications,
            )

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> run_and_stop_supervisor(fn(_supervisor) {
            listen_by_name(notifications, jobs)
            |> is_ok
          })
          |> be_true()
          |> or_fail_with("Expected a subscription through the name")
        }),
        it("the upgrade snippets find and create users", fn(pools) {
          // Act
          let actual_value =
            pools
            |> should
            |> run_with_temporary_table(
              "users",
              "(id serial, name text, email text UNIQUE)",
              fn(held) {
                let created = create_user("Ada", "ada@example.com", held)
                let duplicate = create_user("Ann", "ada@example.com", held)
                let found = find_user(1, held)
                let missing = find_user(9, held)
                #(
                  created_response(created),
                  created_response(duplicate),
                  show_user_response(found),
                  show_user_response(missing),
                )
              },
            )

          // Assert
          actual_value
          |> be_equal(#(
            Response(201, "Created user 1"),
            Response(409, "That email is already taken"),
            Response(200, "Ada"),
            Response(404, "User not found"),
          ))
          |> or_fail_with("Expected the four responses")
        }),
        it("upgrade_connect_database.gleam starts a pool", fn(_pools) {
          // Act
          let actual_value = connect_database()

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> stop_pool()
          |> be_equal(Nil)
          |> or_fail_with("Expected the pool to start")
        }),
      ]),
      group(
        "check_database.gleam after a schema change",
        list.map(all(), fn(version) {
          group(group_name(version), [
            before_all(choose_version(version)),
            it("names a column whose type changed after a run", fn(pools) {
              // Act
              let actual_value =
                pools
                |> should
                |> run_with_temporary_table(
                  "users",
                  "(id int4, email text)",
                  fn(held) {
                    use _deleted <- try(
                      query("DELETE FROM users WHERE id = $1")
                      |> parameter(int, 1)
                      |> affected(held)
                      |> map_error(wrap),
                    )
                    use _found <- try(
                      query("SELECT id, email FROM users WHERE id = $1")
                      |> parameter(int, 1)
                      |> affected(held)
                      |> map_error(wrap),
                    )
                    use Nil <- try(
                      run_sql(
                        "ALTER TABLE users ALTER COLUMN email TYPE int4 USING NULL",
                        held,
                      )
                      |> map_error(wrap),
                    )
                    check_database(held)
                  },
                )

              // Assert
              actual_value
              |> be_error()
              |> describe_each_error()
              |> be_equal([
                "failed: user.find: column 2 (email) is int4, and the query reads it with the text codec",
              ])
              |> or_fail_with("Expected the changed type of email")
            }),
          ])
        }),
      ),
      group("PostgreSQL 17", [
        before_all(choose_version(17)),
        it("job_events.gleam follows a listener through its name", fn(pools) {
          // Arrange
          let notifications = create_listener_name("snippet_notifications")
          let jobs: Subject(ListenMessage) = new_subject()

          // Act
          let actual_value =
            pools
            |> should
            |> run_with_supervised_listener(notifications, fn(gate, connection) {
              use _subscription <- try(
                listen_by_name(notifications, jobs)
                |> map_error(format_error),
              )
              use events <- try(
                job_events(notifications, jobs)
                |> map_error(format_error),
              )
              open_gate(gate)
              use _states <- try(receive_messages(jobs, count: 2, within: 5000))
              use Nil <- try(
                run_sql("NOTIFY jobs, 'build-43'", connection)
                |> map_error(format_error),
              )
              let job = next_job(jobs)
              stop_listener(named_listener(notifications))
              case selector_receive(events, 5000) {
                Ok(ListenerEnded(..)) -> Ok(#(job, "the listener ended"))
                Ok(JobMessage(..)) | Error(Nil) ->
                  Error("no end of the listener")
              }
            })

          // Assert
          actual_value
          |> be_equal(#(Ok("build-43"), "the listener ended"))
          |> or_fail_with("Expected the job, then the end of the listener")
        }),
      ]),
    ],
  )
}

/// The snippets that need no database.
pub fn unit_tests() -> TestSuite {
  unit.describe("the snippets of the guides with no database", [
    unit.it(
      "answer_with_two_posts.gleam answers post.list with two posts",
      fn() {
        // Act
        let titles =
          list_titles(pool.add_connection_interceptor(
            no_database.connection(),
            using: answer_with_two_posts,
          ))

        // Assert
        titles
        |> should
        |> be_ok()
        |> be_equal([#(1, "First"), #(2, "Second")])
        |> or_fail_with("Expected the two posts of the interceptor")
      },
    ),
    unit.it("answer_three_updates.gleam answers UPDATE 3", fn() {
      // Act
      let count =
        query("UPDATE users SET active = false")
        |> named("user.deactivate_all")
        |> affected(pool.add_connection_interceptor(
          no_database.connection(),
          using: answer_three_updates,
        ))

      // Assert
      count
      |> should
      |> be_ok()
      |> be_equal(3)
      |> or_fail_with("Expected 3 rows")
    }),
    unit.it("a simulated deadlock fails the request as retry", fn() {
      // Act
      let outcome =
        query("SELECT 1")
        |> named("account.transfer")
        |> affected(pool.add_connection_interceptor(
          no_database.connection(),
          using: simulate_deadlock,
        ))

      // Assert
      outcome
      |> should
      |> be_error()
      |> have_kind_name()
      |> be_equal("retry")
      |> or_fail_with("Expected the kind retry")
    }),
    unit.it(
      "a simulated lost connection fails the request as unavailable",
      fn() {
        // Act
        let outcome =
          query("SELECT 1")
          |> named("report.build")
          |> affected(pool.add_connection_interceptor(
            no_database.connection(),
            using: simulate_lost_connection,
          ))

        // Assert
        outcome
        |> should
        |> be_error()
        |> have_kind_name()
        |> be_equal("unavailable")
        |> or_fail_with("Expected the kind unavailable")
      },
    ),
    unit.it("a simulated timeout fails the request as timeout", fn() {
      // Act
      let outcome =
        query("SELECT 1")
        |> named("report.build")
        |> affected(pool.add_connection_interceptor(
          no_database.connection(),
          using: simulate_timeout,
        ))

      // Assert
      outcome
      |> should
      |> be_error()
      |> have_kind_name()
      |> be_equal("timeout")
      |> or_fail_with("Expected the kind timeout")
    }),
    unit.it("a refused delete fails the request as failed", fn() {
      // Act
      let outcome =
        query("SELECT 1")
        |> named("user.delete")
        |> affected(pool.add_connection_interceptor(
          no_database.connection(),
          using: refuse_deletes,
        ))

      // Assert
      outcome
      |> should
      |> be_error()
      |> have_kind_name()
      |> be_equal("failed")
      |> or_fail_with("Expected the kind failed")
    }),
    unit.it("answer_user_seven.gleam answers the user 7 itself", fn() {
      // Act
      let email =
        query("SELECT email FROM users WHERE id = $1")
        |> named("user.find")
        |> parameter(int, 7)
        |> one(
          single(codec.text),
          pool.add_connection_interceptor(
            no_database.connection(),
            using: answer_user_seven,
          ),
        )

      // Assert
      email
      |> should
      |> be_ok()
      |> be_equal("ada@example.com")
      |> or_fail_with("Expected the interceptor to answer the user 7")
    }),
    unit.it("answer_user_seven.gleam sends every other user on", fn() {
      // Act
      let email =
        query("SELECT email FROM users WHERE id = $1")
        |> named("user.find")
        |> parameter(int, 8)
        |> one(
          single(codec.text),
          pool.add_connection_interceptor(
            no_database.connection(),
            using: answer_user_seven,
          ),
        )

      // Assert
      email
      |> should
      |> be_error()
      |> have_kind_name()
      |> be_equal("failed")
      |> or_fail_with("Expected the user 8 to go on to the database")
    }),
    unit.it("refuse_audit_copies.gleam refuses a COPY into audit_log", fn() {
      // Act
      let outcome =
        run_copy_from(
          pool.add_connection_interceptor(
            no_database.connection(),
            using: refuse_audit_copies,
          ),
          into: table("audit_log"),
          columns: ["id", "email"],
          rows: [User(id: 1, email: None)],
          write: user_fields,
        )

      // Assert
      outcome
      |> should
      |> be_error()
      |> have_kind_name()
      |> be_equal("failed")
      |> or_fail_with("Expected the kind failed")
    }),
    unit.it("refuse_audit_copies.gleam lets a COPY into users through", fn() {
      // Act
      let count =
        load_users(
          [User(id: 1, email: None)],
          pool.add_connection_interceptor(
            pool.add_connection_interceptor(
              no_database.connection(),
              using: count_copied_rows,
            ),
            using: refuse_audit_copies,
          ),
        )

      // Assert
      count
      |> should
      |> be_ok()
      |> be_equal(1)
      |> or_fail_with(
        "Expected the COPY into users to reach the next interceptor",
      )
    }),
    unit.it("count_copied_rows.gleam counts the rows of a copy_from", fn() {
      // Act
      let count =
        load_users(
          [User(id: 1, email: None), User(id: 2, email: None)],
          pool.add_connection_interceptor(
            no_database.connection(),
            using: count_copied_rows,
          ),
        )

      // Assert
      count
      |> should
      |> be_ok()
      |> be_equal(2)
      |> or_fail_with("Expected the two rows counted")
    }),
    unit.it("answer_user_export.gleam answers a COPY TO with two users", fn() {
      // Act
      let users =
        export_users(pool.add_connection_interceptor(
          no_database.connection(),
          using: answer_user_export,
        ))

      // Assert
      users
      |> should
      |> be_ok()
      |> be_equal([
        User(id: 1, email: Some("ada@example.com")),
        User(id: 2, email: None),
      ])
      |> or_fail_with("Expected the two users of the interceptor")
    }),
    unit.it("replay_server_error.gleam replays a server error", fn() {
      // Arrange
      let unique_violation = with_sql_state(UniqueViolation, None)

      // Act
      let actual_value = replay_server_error(unique_violation)

      // Assert
      actual_value
      |> should
      |> be_equal(Some(Server(unique_violation)))
      |> or_fail_with("Expected the same reason back")
    }),
    unit.it(
      "empty_recording_text.gleam writes the text of an empty recording",
      fn() {
        // Act
        let actual_value = empty_recording_text()

        // Assert
        actual_value
        |> should
        |> be_equal(
          "{\n  \"dream_postgres_recording\": 1,\n  \"entries\": []\n}\n",
        )
        |> or_fail_with("Expected the text of the empty recording")
      },
    ),
    unit.it("begin_recording.json is a recording in the file format", fn() {
      // Arrange
      let path = "test/snippets/begin_recording.json"
      let assert Ok(text) = read(path)
      let assert Ok(bytes) = read_bits(path)

      // Act
      let written =
        read_recording(bytes)
        |> result.map(format_recording)

      // Assert
      written
      |> should
      |> be_ok()
      |> be_equal(text)
      |> or_fail_with("Expected the same text back")
    }),
    unit.it("check_database.gleam needs a database", fn() {
      // Act
      let actual_value = check_database(no_database.connection())

      // Assert
      actual_value
      |> should
      |> be_error()
      |> describe_each_error()
      |> contain(
        "failed: the connection has no database to check the queries against",
      )
      |> or_fail_with("Expected NoDatabaseToVerify")
    }),
  ])
}
