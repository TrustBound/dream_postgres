//// `codec.standard_codecs`: what each mapping says against what its codec
//// accepts on PostgreSQL 16 to 19, the imports of the mappings, and the
//// snippet that finds the codec of a column type.

import dream_postgres/codec.{CodecMapping, standard_codecs}
import dream_test/context
import dream_test/matchers.{be_equal, be_error, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe as unit_describe, it as unit_it}
import dream_test/unit_context.{before_all, describe, group, it}
import fixtures/probe_sessions
import fixtures/server_versions
import gleam/list
import matchers/accept_mapped_types.{accept_mapped_types}
import matchers/match_imports_of_file.{match_imports_of_file}
import snippets/codec_for_type.{codec_for_type}

/// The tests that need no server.
pub fn unit_tests() -> TestSuite {
  unit_describe("codec.standard_codecs", [
    unit_it("finds the int codec for int4", fn() {
      // Act and assert
      codec_for_type("int4")
      |> should
      |> be_ok()
      |> be_equal(
        CodecMapping(
          postgres_types: ["int2", "int4", "int8", "oid"],
          gleam_type: "Int",
          code: "int",
          imports: ["dream_postgres/codec.{int}"],
        ),
      )
      |> or_fail_with("Expected the mapping of codec.int")
    }),
    unit_it("finds the finite date codec first for date", fn() {
      // Act and assert
      codec_for_type("date")
      |> should
      |> be_ok()
      |> be_equal(
        CodecMapping(
          postgres_types: ["date"],
          gleam_type: "Date",
          code: "date",
          imports: [
            "dream_postgres/codec.{date}",
            "gleam/time/calendar.{type Date}",
          ],
        ),
      )
      |> or_fail_with("Expected the mapping of codec.date")
    }),
    unit_it("finds no codec for pg_snapshot", fn() {
      // Act and assert
      codec_for_type("pg_snapshot")
      |> should
      |> be_error()
      |> be_equal(Nil)
      |> or_fail_with("Expected no standard codec for pg_snapshot")
    }),
    unit_it("names imports that compile", fn() {
      // Act and assert
      standard_codecs()
      |> should
      |> match_imports_of_file("test/snippets/codec_mapping_imports.gleam")
      |> or_fail_with("Expected the imports of the imports snippet")
    }),
  ])
}

/// The check of each mapping on each driver server.
pub fn tests() -> TestSuite {
  describe(
    "codec.standard_codecs on PostgreSQL 16 to 19",
    context.setup(probe_sessions.start, teardown: probe_sessions.stop),
    list.map(server_versions.all(), fn(version) {
      group(server_versions.group_name(version), [
        before_all(probe_sessions.choose_version(version)),
        it("int reads every PostgreSQL type of its mapping", fn(sessions) {
          // Act and assert
          codec.int
          |> should
          |> accept_mapped_types(sessions, "int")
          |> be_equal([])
          |> or_fail_with("Expected int to accept each type of its mapping")
        }),
        it("float reads every PostgreSQL type of its mapping", fn(sessions) {
          // Act and assert
          codec.float
          |> should
          |> accept_mapped_types(sessions, "float")
          |> be_equal([])
          |> or_fail_with("Expected float to accept each type of its mapping")
        }),
        it("bool reads every PostgreSQL type of its mapping", fn(sessions) {
          // Act and assert
          codec.bool
          |> should
          |> accept_mapped_types(sessions, "bool")
          |> be_equal([])
          |> or_fail_with("Expected bool to accept each type of its mapping")
        }),
        it("text reads every PostgreSQL type of its mapping", fn(sessions) {
          // Act and assert
          codec.text
          |> should
          |> accept_mapped_types(sessions, "text")
          |> be_equal([])
          |> or_fail_with("Expected text to accept each type of its mapping")
        }),
        it("bytea reads every PostgreSQL type of its mapping", fn(sessions) {
          // Act and assert
          codec.bytea
          |> should
          |> accept_mapped_types(sessions, "bytea")
          |> be_equal([])
          |> or_fail_with("Expected bytea to accept each type of its mapping")
        }),
        it("uuid reads every PostgreSQL type of its mapping", fn(sessions) {
          // Act and assert
          codec.uuid
          |> should
          |> accept_mapped_types(sessions, "uuid")
          |> be_equal([])
          |> or_fail_with("Expected uuid to accept each type of its mapping")
        }),
        it("numeric reads every PostgreSQL type of its mapping", fn(sessions) {
          // Act and assert
          codec.numeric
          |> should
          |> accept_mapped_types(sessions, "numeric")
          |> be_equal([])
          |> or_fail_with("Expected numeric to accept each type of its mapping")
        }),
        it("json reads every PostgreSQL type of its mapping", fn(sessions) {
          // Act and assert
          codec.json
          |> should
          |> accept_mapped_types(sessions, "json")
          |> be_equal([])
          |> or_fail_with("Expected json to accept each type of its mapping")
        }),
        it("jsonb reads every PostgreSQL type of its mapping", fn(sessions) {
          // Act and assert
          codec.jsonb
          |> should
          |> accept_mapped_types(sessions, "jsonb")
          |> be_equal([])
          |> or_fail_with("Expected jsonb to accept each type of its mapping")
        }),
        it("date reads every PostgreSQL type of its mapping", fn(sessions) {
          // Act and assert
          codec.date
          |> should
          |> accept_mapped_types(sessions, "date")
          |> be_equal([])
          |> or_fail_with("Expected date to accept each type of its mapping")
        }),
        it(
          "date_or_infinite reads every PostgreSQL type of its mapping",
          fn(sessions) {
            // Act and assert
            codec.date_or_infinite
            |> should
            |> accept_mapped_types(sessions, "date_or_infinite")
            |> be_equal([])
            |> or_fail_with(
              "Expected date_or_infinite to accept each type of its mapping",
            )
          },
        ),
        it("time reads every PostgreSQL type of its mapping", fn(sessions) {
          // Act and assert
          codec.time
          |> should
          |> accept_mapped_types(sessions, "time")
          |> be_equal([])
          |> or_fail_with("Expected time to accept each type of its mapping")
        }),
        it(
          "time_with_offset reads every PostgreSQL type of its mapping",
          fn(sessions) {
            // Act and assert
            codec.time_with_offset
            |> should
            |> accept_mapped_types(sessions, "time_with_offset")
            |> be_equal([])
            |> or_fail_with(
              "Expected time_with_offset to accept each type of its mapping",
            )
          },
        ),
        it("timestamp reads every PostgreSQL type of its mapping", fn(sessions) {
          // Act and assert
          codec.timestamp
          |> should
          |> accept_mapped_types(sessions, "timestamp")
          |> be_equal([])
          |> or_fail_with(
            "Expected timestamp to accept each type of its mapping",
          )
        }),
        it(
          "timestamp_or_infinite reads every PostgreSQL type of its mapping",
          fn(sessions) {
            // Act and assert
            codec.timestamp_or_infinite
            |> should
            |> accept_mapped_types(sessions, "timestamp_or_infinite")
            |> be_equal([])
            |> or_fail_with(
              "Expected timestamp_or_infinite to accept each type of its mapping",
            )
          },
        ),
        it(
          "timestamp_with_time_zone reads every PostgreSQL type of its mapping",
          fn(sessions) {
            // Act and assert
            codec.timestamp_with_time_zone
            |> should
            |> accept_mapped_types(sessions, "timestamp_with_time_zone")
            |> be_equal([])
            |> or_fail_with(
              "Expected timestamp_with_time_zone to accept each type of its mapping",
            )
          },
        ),
        it(
          "timestamp_with_time_zone_or_infinite reads every PostgreSQL type of its mapping",
          fn(sessions) {
            // Act and assert
            codec.timestamp_with_time_zone_or_infinite
            |> should
            |> accept_mapped_types(
              sessions,
              "timestamp_with_time_zone_or_infinite",
            )
            |> be_equal([])
            |> or_fail_with(
              "Expected timestamp_with_time_zone_or_infinite to accept each type of its mapping",
            )
          },
        ),
        it("interval reads every PostgreSQL type of its mapping", fn(sessions) {
          // Act and assert
          codec.interval
          |> should
          |> accept_mapped_types(sessions, "interval")
          |> be_equal([])
          |> or_fail_with(
            "Expected interval to accept each type of its mapping",
          )
        }),
        it(
          "interval_or_infinite reads every PostgreSQL type of its mapping",
          fn(sessions) {
            // Act and assert
            codec.interval_or_infinite
            |> should
            |> accept_mapped_types(sessions, "interval_or_infinite")
            |> be_equal([])
            |> or_fail_with(
              "Expected interval_or_infinite to accept each type of its mapping",
            )
          },
        ),
        it(
          "ip_network reads every PostgreSQL type of its mapping",
          fn(sessions) {
            // Act and assert
            codec.ip_network
            |> should
            |> accept_mapped_types(sessions, "ip_network")
            |> be_equal([])
            |> or_fail_with(
              "Expected ip_network to accept each type of its mapping",
            )
          },
        ),
        it(
          "mac_address reads every PostgreSQL type of its mapping",
          fn(sessions) {
            // Act and assert
            codec.mac_address
            |> should
            |> accept_mapped_types(sessions, "mac_address")
            |> be_equal([])
            |> or_fail_with(
              "Expected mac_address to accept each type of its mapping",
            )
          },
        ),
        it(
          "bit_string reads every PostgreSQL type of its mapping",
          fn(sessions) {
            // Act and assert
            codec.bit_string
            |> should
            |> accept_mapped_types(sessions, "bit_string")
            |> be_equal([])
            |> or_fail_with(
              "Expected bit_string to accept each type of its mapping",
            )
          },
        ),
        it("tid reads every PostgreSQL type of its mapping", fn(sessions) {
          // Act and assert
          codec.tid
          |> should
          |> accept_mapped_types(sessions, "tid")
          |> be_equal([])
          |> or_fail_with("Expected tid to accept each type of its mapping")
        }),
        it("hstore() reads every PostgreSQL type of its mapping", fn(sessions) {
          // Act and assert
          codec.hstore()
          |> should
          |> accept_mapped_types(sessions, "hstore()")
          |> be_equal([])
          |> or_fail_with(
            "Expected hstore() to accept each type of its mapping",
          )
        }),
        it("point reads every PostgreSQL type of its mapping", fn(sessions) {
          // Act and assert
          codec.point
          |> should
          |> accept_mapped_types(sessions, "point")
          |> be_equal([])
          |> or_fail_with("Expected point to accept each type of its mapping")
        }),
        it("line reads every PostgreSQL type of its mapping", fn(sessions) {
          // Act and assert
          codec.line
          |> should
          |> accept_mapped_types(sessions, "line")
          |> be_equal([])
          |> or_fail_with("Expected line to accept each type of its mapping")
        }),
        it(
          "line_segment reads every PostgreSQL type of its mapping",
          fn(sessions) {
            // Act and assert
            codec.line_segment
            |> should
            |> accept_mapped_types(sessions, "line_segment")
            |> be_equal([])
            |> or_fail_with(
              "Expected line_segment to accept each type of its mapping",
            )
          },
        ),
        it("box reads every PostgreSQL type of its mapping", fn(sessions) {
          // Act and assert
          codec.box
          |> should
          |> accept_mapped_types(sessions, "box")
          |> be_equal([])
          |> or_fail_with("Expected box to accept each type of its mapping")
        }),
        it("path reads every PostgreSQL type of its mapping", fn(sessions) {
          // Act and assert
          codec.path
          |> should
          |> accept_mapped_types(sessions, "path")
          |> be_equal([])
          |> or_fail_with("Expected path to accept each type of its mapping")
        }),
        it("polygon reads every PostgreSQL type of its mapping", fn(sessions) {
          // Act and assert
          codec.polygon
          |> should
          |> accept_mapped_types(sessions, "polygon")
          |> be_equal([])
          |> or_fail_with("Expected polygon to accept each type of its mapping")
        }),
        it("circle reads every PostgreSQL type of its mapping", fn(sessions) {
          // Act and assert
          codec.circle
          |> should
          |> accept_mapped_types(sessions, "circle")
          |> be_equal([])
          |> or_fail_with("Expected circle to accept each type of its mapping")
        }),
        it(
          "text_search_vector reads every PostgreSQL type of its mapping",
          fn(sessions) {
            // Act and assert
            codec.text_search_vector
            |> should
            |> accept_mapped_types(sessions, "text_search_vector")
            |> be_equal([])
            |> or_fail_with(
              "Expected text_search_vector to accept each type of its mapping",
            )
          },
        ),
        it(
          "text_search_query reads every PostgreSQL type of its mapping",
          fn(sessions) {
            // Act and assert
            codec.text_search_query
            |> should
            |> accept_mapped_types(sessions, "text_search_query")
            |> be_equal([])
            |> or_fail_with(
              "Expected text_search_query to accept each type of its mapping",
            )
          },
        ),
        it("xml reads every PostgreSQL type of its mapping", fn(sessions) {
          // Act and assert
          codec.xml
          |> should
          |> accept_mapped_types(sessions, "xml")
          |> be_equal([])
          |> or_fail_with("Expected xml to accept each type of its mapping")
        }),
        it("json_path reads every PostgreSQL type of its mapping", fn(sessions) {
          // Act and assert
          codec.json_path
          |> should
          |> accept_mapped_types(sessions, "json_path")
          |> be_equal([])
          |> or_fail_with(
            "Expected json_path to accept each type of its mapping",
          )
        }),
        it("money reads every PostgreSQL type of its mapping", fn(sessions) {
          // Act and assert
          codec.money
          |> should
          |> accept_mapped_types(sessions, "money")
          |> be_equal([])
          |> or_fail_with("Expected money to accept each type of its mapping")
        }),
        it(
          "log_sequence_number reads every PostgreSQL type of its mapping",
          fn(sessions) {
            // Act and assert
            codec.log_sequence_number
            |> should
            |> accept_mapped_types(sessions, "log_sequence_number")
            |> be_equal([])
            |> or_fail_with(
              "Expected log_sequence_number to accept each type of its mapping",
            )
          },
        ),
        it(
          "transaction_id reads every PostgreSQL type of its mapping",
          fn(sessions) {
            // Act and assert
            codec.transaction_id
            |> should
            |> accept_mapped_types(sessions, "transaction_id")
            |> be_equal([])
            |> or_fail_with(
              "Expected transaction_id to accept each type of its mapping",
            )
          },
        ),
        it(
          "label_path reads every PostgreSQL type of its mapping",
          fn(sessions) {
            // Act and assert
            codec.label_path
            |> should
            |> accept_mapped_types(sessions, "label_path")
            |> be_equal([])
            |> or_fail_with(
              "Expected label_path to accept each type of its mapping",
            )
          },
        ),
        it(
          "label_path_query reads every PostgreSQL type of its mapping",
          fn(sessions) {
            // Act and assert
            codec.label_path_query
            |> should
            |> accept_mapped_types(sessions, "label_path_query")
            |> be_equal([])
            |> or_fail_with(
              "Expected label_path_query to accept each type of its mapping",
            )
          },
        ),
        it(
          "label_path_text_query reads every PostgreSQL type of its mapping",
          fn(sessions) {
            // Act and assert
            codec.label_path_text_query
            |> should
            |> accept_mapped_types(sessions, "label_path_text_query")
            |> be_equal([])
            |> or_fail_with(
              "Expected label_path_text_query to accept each type of its mapping",
            )
          },
        ),
        it("vector reads every PostgreSQL type of its mapping", fn(sessions) {
          // Act and assert
          codec.vector
          |> should
          |> accept_mapped_types(sessions, "vector")
          |> be_equal([])
          |> or_fail_with("Expected vector to accept each type of its mapping")
        }),
        it(
          "half_vector reads every PostgreSQL type of its mapping",
          fn(sessions) {
            // Act and assert
            codec.half_vector
            |> should
            |> accept_mapped_types(sessions, "half_vector")
            |> be_equal([])
            |> or_fail_with(
              "Expected half_vector to accept each type of its mapping",
            )
          },
        ),
        it(
          "sparse_vector reads every PostgreSQL type of its mapping",
          fn(sessions) {
            // Act and assert
            codec.sparse_vector
            |> should
            |> accept_mapped_types(sessions, "sparse_vector")
            |> be_equal([])
            |> or_fail_with(
              "Expected sparse_vector to accept each type of its mapping",
            )
          },
        ),
      ])
    }),
  )
}
