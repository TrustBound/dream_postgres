//// The text forms of the values against PostgreSQL 16 to 19. Each test
//// writes a Gleam value as `$1` and checks that the server's text of it
//// is the text that the value's `to_string` function gives.

import dream_postgres/codec.{
  box, circle, date_or_infinite, half_vector, interval, ip_network, line,
  line_segment, path, point, polygon, sparse_vector, text, text_search_query,
  text_search_vector,
}
import dream_postgres/geometry.{
  Box, Circle, Line, LineSegment, Path, Point, Polygon, box_to_string,
  circle_to_string, line_segment_to_string, line_to_string, path_to_string,
  point_to_string, polygon_to_string,
}
import dream_postgres/network.{IpNetwork, Ipv4, Ipv6}
import dream_postgres/range.{
  EmptyRange, Exclusive, Inclusive, Range, Unbounded, range_to_string,
}
import dream_postgres/text_search.{
  And, EmptyQuery, Lexeme, Not, Or, Phrase, Term, WeightA, WeightB, WeightC,
  WeightD, ts_query_to_string, ts_vector_to_string,
}
import dream_postgres/tid.{Tid, tid_to_string}
import dream_postgres/time.{
  Finite, Interval, NegativeInfinity, PositiveInfinity, interval_to_string,
}
import dream_postgres/vector.{
  dict_to_sparse_vector, half_vector_to_string, list_to_half_vector,
  list_to_vector, sparse_vector_to_string, vector_to_string,
}
import dream_test/context.{setup}
import dream_test/matchers.{be_equal, be_ok, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit_context.{before_all, describe, group, it}
import fixtures/probe_sessions.{choose_version, start, stop}
import fixtures/server_versions.{all, group_name}
import fixtures/text_form_elements.{infinite_date_text, network_address_text}
import gleam/dict.{from_list, new}
import gleam/function.{identity}
import gleam/int.{to_string}
import gleam/list.{map}
import gleam/time/calendar.{Date, January}
import matchers/match_server_text.{match_server_text}

/// The text form tests on each driver server.
pub fn tests() -> TestSuite {
  describe(
    "text forms on PostgreSQL 16 to 19",
    setup(start, teardown: stop),
    map(all(), fn(version) {
      group(group_name(version), [
        before_all(choose_version(version)),
        // The intervals.
        it(
          "gives the server's text 1 year 2 mons 3 days 01:02:03.000004 of an interval",
          fn(sessions) {
            // Act
            let actual_value =
              Interval(months: 14, days: 3, microseconds: 3_723_000_004)
              |> should
              |> match_server_text(
                sessions,
                interval,
                "$1::interval::text",
                interval_to_string,
              )

            // Assert
            actual_value
            |> be_equal("1 year 2 mons 3 days 01:02:03.000004")
            |> or_fail_with(
              "Expected the server's text 1 year 2 mons 3 days 01:02:03.000004",
            )
          },
        ),
        it(
          "gives the server's text -1 mons +2 days of an interval",
          fn(sessions) {
            // Act
            let actual_value =
              Interval(months: -1, days: 2, microseconds: 0)
              |> should
              |> match_server_text(
                sessions,
                interval,
                "$1::interval::text",
                interval_to_string,
              )

            // Assert
            actual_value
            |> be_equal("-1 mons +2 days")
            |> or_fail_with("Expected the server's text -1 mons +2 days")
          },
        ),
        it(
          "gives the server's text 1 mon -2 days -03:00:00 of an interval",
          fn(sessions) {
            // Act
            let actual_value =
              Interval(months: 1, days: -2, microseconds: -10_800_000_000)
              |> should
              |> match_server_text(
                sessions,
                interval,
                "$1::interval::text",
                interval_to_string,
              )

            // Assert
            actual_value
            |> be_equal("1 mon -2 days -03:00:00")
            |> or_fail_with(
              "Expected the server's text 1 mon -2 days -03:00:00",
            )
          },
        ),
        it(
          "gives the server's text -1 days +03:00:00 of an interval",
          fn(sessions) {
            // Act
            let actual_value =
              Interval(months: 0, days: -1, microseconds: 10_800_000_000)
              |> should
              |> match_server_text(
                sessions,
                interval,
                "$1::interval::text",
                interval_to_string,
              )

            // Assert
            actual_value
            |> be_equal("-1 days +03:00:00")
            |> or_fail_with("Expected the server's text -1 days +03:00:00")
          },
        ),
        it(
          "gives the server's text -1 years -2 mons of an interval",
          fn(sessions) {
            // Act
            let actual_value =
              Interval(months: -14, days: 0, microseconds: 0)
              |> should
              |> match_server_text(
                sessions,
                interval,
                "$1::interval::text",
                interval_to_string,
              )

            // Assert
            actual_value
            |> be_equal("-1 years -2 mons")
            |> or_fail_with("Expected the server's text -1 years -2 mons")
          },
        ),
        it("gives the server's text 1 year 1 day of an interval", fn(sessions) {
          // Act
          let actual_value =
            Interval(months: 12, days: 1, microseconds: 0)
            |> should
            |> match_server_text(
              sessions,
              interval,
              "$1::interval::text",
              interval_to_string,
            )

          // Assert
          actual_value
          |> be_equal("1 year 1 day")
          |> or_fail_with("Expected the server's text 1 year 1 day")
        }),
        it("gives the server's text 00:00:00 of an interval", fn(sessions) {
          // Act
          let actual_value =
            Interval(months: 0, days: 0, microseconds: 0)
            |> should
            |> match_server_text(
              sessions,
              interval,
              "$1::interval::text",
              interval_to_string,
            )

          // Assert
          actual_value
          |> be_equal("00:00:00")
          |> or_fail_with("Expected the server's text 00:00:00")
        }),
        it("gives the server's text 00:00:00.5 of an interval", fn(sessions) {
          // Act
          let actual_value =
            Interval(months: 0, days: 0, microseconds: 500_000)
            |> should
            |> match_server_text(
              sessions,
              interval,
              "$1::interval::text",
              interval_to_string,
            )

          // Assert
          actual_value
          |> be_equal("00:00:00.5")
          |> or_fail_with("Expected the server's text 00:00:00.5")
        }),
        it(
          "gives the server's text -00:00:00.000001 of an interval",
          fn(sessions) {
            // Act
            let actual_value =
              Interval(months: 0, days: 0, microseconds: -1)
              |> should
              |> match_server_text(
                sessions,
                interval,
                "$1::interval::text",
                interval_to_string,
              )

            // Assert
            actual_value
            |> be_equal("-00:00:00.000001")
            |> or_fail_with("Expected the server's text -00:00:00.000001")
          },
        ),
        it("gives the server's text 100:00:00 of an interval", fn(sessions) {
          // Act
          let actual_value =
            Interval(months: 0, days: 0, microseconds: 360_000_000_000)
            |> should
            |> match_server_text(
              sessions,
              interval,
              "$1::interval::text",
              interval_to_string,
            )

          // Assert
          actual_value
          |> be_equal("100:00:00")
          |> or_fail_with("Expected the server's text 100:00:00")
        }),
        // The ranges.
        it("gives the server's text [1,10) of an int4range", fn(sessions) {
          // Act
          let actual_value =
            Range(lower: Inclusive(1), upper: Exclusive(10))
            |> should
            |> match_server_text(
              sessions,
              codec.range(codec.int),
              "$1::int4range::text",
              range_to_string(_, to_string),
            )

          // Assert
          actual_value
          |> be_equal("[1,10)")
          |> or_fail_with("Expected the server's text [1,10)")
        }),
        it("gives the server's text (,5) of an int4range", fn(sessions) {
          // Act
          let actual_value =
            Range(lower: Unbounded, upper: Exclusive(5))
            |> should
            |> match_server_text(
              sessions,
              codec.range(codec.int),
              "$1::int4range::text",
              range_to_string(_, to_string),
            )

          // Assert
          actual_value
          |> be_equal("(,5)")
          |> or_fail_with("Expected the server's text (,5)")
        }),
        it("gives the server's text (,) of an int4range", fn(sessions) {
          // Act
          let actual_value =
            Range(lower: Unbounded, upper: Unbounded)
            |> should
            |> match_server_text(
              sessions,
              codec.range(codec.int),
              "$1::int4range::text",
              range_to_string(_, to_string),
            )

          // Assert
          actual_value
          |> be_equal("(,)")
          |> or_fail_with("Expected the server's text (,)")
        }),
        it("gives the server's text empty of an int4range", fn(sessions) {
          // Act
          let actual_value =
            EmptyRange
            |> should
            |> match_server_text(
              sessions,
              codec.range(codec.int),
              "$1::int4range::text",
              range_to_string(_, to_string),
            )

          // Assert
          actual_value
          |> be_equal("empty")
          |> or_fail_with("Expected the server's text empty")
        }),
        it(
          "gives the server's text [\"a b\",\"c,d\") of a text range",
          fn(sessions) {
            // Act
            let actual_value =
              Range(lower: Inclusive("a b"), upper: Exclusive("c,d"))
              |> should
              |> match_server_text(
                sessions,
                codec.range(text),
                "$1::pg_temp.probe_word_range::text",
                range_to_string(_, identity),
              )

            // Assert
            actual_value
            |> be_equal("[\"a b\",\"c,d\")")
            |> or_fail_with("Expected the server's text [\"a b\",\"c,d\")")
          },
        ),
        it("gives the server's text (\"\",x] of a text range", fn(sessions) {
          // Act
          let actual_value =
            Range(lower: Exclusive(""), upper: Inclusive("x"))
            |> should
            |> match_server_text(
              sessions,
              codec.range(text),
              "$1::pg_temp.probe_word_range::text",
              range_to_string(_, identity),
            )

          // Assert
          actual_value
          |> be_equal("(\"\",x]")
          |> or_fail_with("Expected the server's text (\"\",x]")
        }),
        it(
          "gives the server's text [\"b\\\\s\",\"q\"\"t\"] of a text range",
          fn(sessions) {
            // Act
            let actual_value =
              Range(lower: Inclusive("b\\s"), upper: Inclusive("q\"t"))
              |> should
              |> match_server_text(
                sessions,
                codec.range(text),
                "$1::pg_temp.probe_word_range::text",
                range_to_string(_, identity),
              )

            // Assert
            actual_value
            |> be_equal("[\"b\\\\s\",\"q\"\"t\"]")
            |> or_fail_with(
              "Expected the server's text [\"b\\\\s\",\"q\"\"t\"]",
            )
          },
        ),
        it(
          "gives the server's text [\"(p\",\"[q\") of a text range",
          fn(sessions) {
            // Act
            let actual_value =
              Range(lower: Inclusive("(p"), upper: Exclusive("[q"))
              |> should
              |> match_server_text(
                sessions,
                codec.range(text),
                "$1::pg_temp.probe_word_range::text",
                range_to_string(_, identity),
              )

            // Assert
            actual_value
            |> be_equal("[\"(p\",\"[q\")")
            |> or_fail_with("Expected the server's text [\"(p\",\"[q\")")
          },
        ),
        it(
          "gives the server's text [\"a)\",\"a]\") of a text range",
          fn(sessions) {
            // Act
            let actual_value =
              Range(lower: Inclusive("a)"), upper: Exclusive("a]"))
              |> should
              |> match_server_text(
                sessions,
                codec.range(text),
                "$1::pg_temp.probe_word_range::text",
                range_to_string(_, identity),
              )

            // Assert
            actual_value
            |> be_equal("[\"a)\",\"a]\")")
            |> or_fail_with("Expected the server's text [\"a)\",\"a]\")")
          },
        ),
        it(
          "gives the server's text [\"tab\there\",zz) of a text range",
          fn(sessions) {
            // Act
            let actual_value =
              Range(lower: Inclusive("tab\there"), upper: Exclusive("zz"))
              |> should
              |> match_server_text(
                sessions,
                codec.range(text),
                "$1::pg_temp.probe_word_range::text",
                range_to_string(_, identity),
              )

            // Assert
            actual_value
            |> be_equal("[\"tab\there\",zz)")
            |> or_fail_with("Expected the server's text [\"tab\there\",zz)")
          },
        ),
        it(
          "gives the server's text [\"line\nend\",zz) of a text range",
          fn(sessions) {
            // Act
            let actual_value =
              Range(lower: Inclusive("line\nend"), upper: Exclusive("zz"))
              |> should
              |> match_server_text(
                sessions,
                codec.range(text),
                "$1::pg_temp.probe_word_range::text",
                range_to_string(_, identity),
              )

            // Assert
            actual_value
            |> be_equal("[\"line\nend\",zz)")
            |> or_fail_with("Expected the server's text [\"line\nend\",zz)")
          },
        ),
        it("gives the server's text [plain,) of a text range", fn(sessions) {
          // Act
          let actual_value =
            Range(lower: Inclusive("plain"), upper: Unbounded)
            |> should
            |> match_server_text(
              sessions,
              codec.range(text),
              "$1::pg_temp.probe_word_range::text",
              range_to_string(_, identity),
            )

          // Assert
          actual_value
          |> be_equal("[plain,)")
          |> or_fail_with("Expected the server's text [plain,)")
        }),
        it(
          "gives the server's text [-infinity,2024-01-01) of a daterange",
          fn(sessions) {
            // Act
            let actual_value =
              Range(
                lower: Inclusive(NegativeInfinity),
                upper: Exclusive(Finite(Date(2024, January, 1))),
              )
              |> should
              |> match_server_text(
                sessions,
                codec.range(date_or_infinite),
                "$1::daterange::text",
                range_to_string(_, infinite_date_text),
              )

            // Assert
            actual_value
            |> be_equal("[-infinity,2024-01-01)")
            |> or_fail_with("Expected the server's text [-infinity,2024-01-01)")
          },
        ),
        it(
          "gives the server's text [2024-01-01,infinity) of a daterange",
          fn(sessions) {
            // Act
            let actual_value =
              Range(
                lower: Inclusive(Finite(Date(2024, January, 1))),
                upper: Exclusive(PositiveInfinity),
              )
              |> should
              |> match_server_text(
                sessions,
                codec.range(date_or_infinite),
                "$1::daterange::text",
                range_to_string(_, infinite_date_text),
              )

            // Assert
            actual_value
            |> be_equal("[2024-01-01,infinity)")
            |> or_fail_with("Expected the server's text [2024-01-01,infinity)")
          },
        ),
        // The row version places and the IP addresses.
        it("gives the server's text (0,1) of a tid", fn(sessions) {
          // Act
          let actual_value =
            Tid(block: 0, offset: 1)
            |> should
            |> match_server_text(
              sessions,
              codec.tid,
              "$1::tid::text",
              tid_to_string,
            )

          // Assert
          actual_value
          |> be_equal("(0,1)")
          |> or_fail_with("Expected the server's text (0,1)")
        }),
        it("gives the server's text (4294967295,65535) of a tid", fn(sessions) {
          // Act
          let actual_value =
            Tid(block: 4_294_967_295, offset: 65_535)
            |> should
            |> match_server_text(
              sessions,
              codec.tid,
              "$1::tid::text",
              tid_to_string,
            )

          // Assert
          actual_value
          |> be_equal("(4294967295,65535)")
          |> or_fail_with("Expected the server's text (4294967295,65535)")
        }),
        it("gives the server's text 192.168.0.1 of an IP address", fn(sessions) {
          // Act
          let actual_value =
            IpNetwork(Ipv4(192, 168, 0, 1), 32)
            |> should
            |> match_server_text(
              sessions,
              ip_network,
              "host($1::inet)",
              network_address_text,
            )

          // Assert
          actual_value
          |> be_equal("192.168.0.1")
          |> or_fail_with("Expected the server's text 192.168.0.1")
        }),
        it("gives the server's text ::1 of an IP address", fn(sessions) {
          // Act
          let actual_value =
            IpNetwork(Ipv6(0, 0, 0, 0, 0, 0, 0, 1), 128)
            |> should
            |> match_server_text(
              sessions,
              ip_network,
              "host($1::inet)",
              network_address_text,
            )

          // Assert
          actual_value
          |> be_equal("::1")
          |> or_fail_with("Expected the server's text ::1")
        }),
        it("gives the server's text 2001:db8::1 of an IP address", fn(sessions) {
          // Act
          let actual_value =
            IpNetwork(Ipv6(0x2001, 0xdb8, 0, 0, 0, 0, 0, 1), 128)
            |> should
            |> match_server_text(
              sessions,
              ip_network,
              "host($1::inet)",
              network_address_text,
            )

          // Assert
          actual_value
          |> be_equal("2001:db8::1")
          |> or_fail_with("Expected the server's text 2001:db8::1")
        }),
        it(
          "gives the server's text ::ffff:1.2.3.4 of an IP address",
          fn(sessions) {
            // Act
            let actual_value =
              IpNetwork(Ipv6(0, 0, 0, 0, 0, 0xffff, 0x0102, 0x0304), 128)
              |> should
              |> match_server_text(
                sessions,
                ip_network,
                "host($1::inet)",
                network_address_text,
              )

            // Assert
            actual_value
            |> be_equal("::ffff:1.2.3.4")
            |> or_fail_with("Expected the server's text ::ffff:1.2.3.4")
          },
        ),
        it(
          "gives the server's text 2001:db8:1:2:3:4:5:6 of an IP address",
          fn(sessions) {
            // Act
            let actual_value =
              IpNetwork(Ipv6(0x2001, 0xdb8, 1, 2, 3, 4, 5, 6), 128)
              |> should
              |> match_server_text(
                sessions,
                ip_network,
                "host($1::inet)",
                network_address_text,
              )

            // Assert
            actual_value
            |> be_equal("2001:db8:1:2:3:4:5:6")
            |> or_fail_with("Expected the server's text 2001:db8:1:2:3:4:5:6")
          },
        ),
        // The text search types.
        it(
          "gives the server's text 'a':1A,2B,3C,4 'b' 'back\\\\slash':5 'it''s' of a tsvector",
          fn(sessions) {
            // Act
            let actual_value =
              [
                Lexeme("a", [
                  #(1, WeightA),
                  #(2, WeightB),
                  #(3, WeightC),
                  #(4, WeightD),
                ]),
                Lexeme("b", []),
                Lexeme("back\\slash", [#(5, WeightD)]),
                Lexeme("it's", []),
              ]
              |> should
              |> match_server_text(
                sessions,
                text_search_vector,
                "$1::tsvector::text",
                ts_vector_to_string,
              )

            // Assert
            actual_value
            |> be_equal("'a':1A,2B,3C,4 'b' 'back\\\\slash':5 'it''s'")
            |> or_fail_with(
              "Expected the server's text 'a':1A,2B,3C,4 'b' 'back\\\\slash':5 'it''s'",
            )
          },
        ),
        it("gives the server's text the empty text of a tsvector", fn(sessions) {
          // Act
          let actual_value =
            []
            |> should
            |> match_server_text(
              sessions,
              text_search_vector,
              "$1::tsvector::text",
              ts_vector_to_string,
            )

          // Assert
          actual_value
          |> be_equal("")
          |> or_fail_with("Expected the server's text the empty text")
        }),
        it("gives the server's text 'a' & 'b' | 'c' of a tsquery", fn(sessions) {
          // Act
          let actual_value =
            Or(
              And(
                Term(word: "a", weights: [], prefix: False),
                Term(word: "b", weights: [], prefix: False),
              ),
              Term(word: "c", weights: [], prefix: False),
            )
            |> should
            |> match_server_text(
              sessions,
              text_search_query,
              "$1::tsquery::text",
              ts_query_to_string,
            )

          // Assert
          actual_value
          |> be_equal("'a' & 'b' | 'c'")
          |> or_fail_with("Expected the server's text 'a' & 'b' | 'c'")
        }),
        it(
          "gives the server's text ( 'a' | 'b' ) & 'c' of a tsquery",
          fn(sessions) {
            // Act
            let actual_value =
              And(
                Or(
                  Term(word: "a", weights: [], prefix: False),
                  Term(word: "b", weights: [], prefix: False),
                ),
                Term(word: "c", weights: [], prefix: False),
              )
              |> should
              |> match_server_text(
                sessions,
                text_search_query,
                "$1::tsquery::text",
                ts_query_to_string,
              )

            // Assert
            actual_value
            |> be_equal("( 'a' | 'b' ) & 'c'")
            |> or_fail_with("Expected the server's text ( 'a' | 'b' ) & 'c'")
          },
        ),
        it("gives the server's text !( 'a' & 'b' ) of a tsquery", fn(sessions) {
          // Act
          let actual_value =
            Not(And(
              Term(word: "a", weights: [], prefix: False),
              Term(word: "b", weights: [], prefix: False),
            ))
            |> should
            |> match_server_text(
              sessions,
              text_search_query,
              "$1::tsquery::text",
              ts_query_to_string,
            )

          // Assert
          actual_value
          |> be_equal("!( 'a' & 'b' )")
          |> or_fail_with("Expected the server's text !( 'a' & 'b' )")
        }),
        it("gives the server's text !!'a' of a tsquery", fn(sessions) {
          // Act
          let actual_value =
            Not(Not(Term(word: "a", weights: [], prefix: False)))
            |> should
            |> match_server_text(
              sessions,
              text_search_query,
              "$1::tsquery::text",
              ts_query_to_string,
            )

          // Assert
          actual_value
          |> be_equal("!!'a'")
          |> or_fail_with("Expected the server's text !!'a'")
        }),
        it(
          "gives the server's text 'a' <-> ( 'b' <-> 'c' ) of a tsquery",
          fn(sessions) {
            // Act
            let actual_value =
              Phrase(
                distance: 1,
                left: Term(word: "a", weights: [], prefix: False),
                right: Phrase(
                  distance: 1,
                  left: Term(word: "b", weights: [], prefix: False),
                  right: Term(word: "c", weights: [], prefix: False),
                ),
              )
              |> should
              |> match_server_text(
                sessions,
                text_search_query,
                "$1::tsquery::text",
                ts_query_to_string,
              )

            // Assert
            actual_value
            |> be_equal("'a' <-> ( 'b' <-> 'c' )")
            |> or_fail_with(
              "Expected the server's text 'a' <-> ( 'b' <-> 'c' )",
            )
          },
        ),
        it(
          "gives the server's text 'a' <-> 'b' <-> 'c' of a tsquery",
          fn(sessions) {
            // Act
            let actual_value =
              Phrase(
                distance: 1,
                left: Phrase(
                  distance: 1,
                  left: Term(word: "a", weights: [], prefix: False),
                  right: Term(word: "b", weights: [], prefix: False),
                ),
                right: Term(word: "c", weights: [], prefix: False),
              )
              |> should
              |> match_server_text(
                sessions,
                text_search_query,
                "$1::tsquery::text",
                ts_query_to_string,
              )

            // Assert
            actual_value
            |> be_equal("'a' <-> 'b' <-> 'c'")
            |> or_fail_with("Expected the server's text 'a' <-> 'b' <-> 'c'")
          },
        ),
        it(
          "gives the server's text ( 'a' & 'b' ) <-> 'c' of a tsquery",
          fn(sessions) {
            // Act
            let actual_value =
              Phrase(
                distance: 1,
                left: And(
                  Term(word: "a", weights: [], prefix: False),
                  Term(word: "b", weights: [], prefix: False),
                ),
                right: Term(word: "c", weights: [], prefix: False),
              )
              |> should
              |> match_server_text(
                sessions,
                text_search_query,
                "$1::tsquery::text",
                ts_query_to_string,
              )

            // Assert
            actual_value
            |> be_equal("( 'a' & 'b' ) <-> 'c'")
            |> or_fail_with("Expected the server's text ( 'a' & 'b' ) <-> 'c'")
          },
        ),
        it("gives the server's text 'a' <3> 'b' of a tsquery", fn(sessions) {
          // Act
          let actual_value =
            Phrase(
              distance: 3,
              left: Term(word: "a", weights: [], prefix: False),
              right: Term(word: "b", weights: [], prefix: False),
            )
            |> should
            |> match_server_text(
              sessions,
              text_search_query,
              "$1::tsquery::text",
              ts_query_to_string,
            )

          // Assert
          actual_value
          |> be_equal("'a' <3> 'b'")
          |> or_fail_with("Expected the server's text 'a' <3> 'b'")
        }),
        it("gives the server's text 'a' <0> 'b' of a tsquery", fn(sessions) {
          // Act
          let actual_value =
            Phrase(
              distance: 0,
              left: Term(word: "a", weights: [], prefix: False),
              right: Term(word: "b", weights: [], prefix: False),
            )
            |> should
            |> match_server_text(
              sessions,
              text_search_query,
              "$1::tsquery::text",
              ts_query_to_string,
            )

          // Assert
          actual_value
          |> be_equal("'a' <0> 'b'")
          |> or_fail_with("Expected the server's text 'a' <0> 'b'")
        }),
        it("gives the server's text 'a':*AB & 'b':D of a tsquery", fn(sessions) {
          // Act
          let actual_value =
            And(
              Term(word: "a", weights: [WeightB, WeightA], prefix: True),
              Term(word: "b", weights: [WeightD], prefix: False),
            )
            |> should
            |> match_server_text(
              sessions,
              text_search_query,
              "$1::tsquery::text",
              ts_query_to_string,
            )

          // Assert
          actual_value
          |> be_equal("'a':*AB & 'b':D")
          |> or_fail_with("Expected the server's text 'a':*AB & 'b':D")
        }),
        it("gives the server's text 'sup':* of a tsquery", fn(sessions) {
          // Act
          let actual_value =
            Term(word: "sup", weights: [], prefix: True)
            |> should
            |> match_server_text(
              sessions,
              text_search_query,
              "$1::tsquery::text",
              ts_query_to_string,
            )

          // Assert
          actual_value
          |> be_equal("'sup':*")
          |> or_fail_with("Expected the server's text 'sup':*")
        }),
        it(
          "gives the server's text 'it''s' & 'x\\\\y' of a tsquery",
          fn(sessions) {
            // Act
            let actual_value =
              And(
                Term(word: "it's", weights: [], prefix: False),
                Term(word: "x\\y", weights: [], prefix: False),
              )
              |> should
              |> match_server_text(
                sessions,
                text_search_query,
                "$1::tsquery::text",
                ts_query_to_string,
              )

            // Assert
            actual_value
            |> be_equal("'it''s' & 'x\\\\y'")
            |> or_fail_with("Expected the server's text 'it''s' & 'x\\\\y'")
          },
        ),
        it("gives the server's text the empty text of a tsquery", fn(sessions) {
          // Act
          let actual_value =
            EmptyQuery
            |> should
            |> match_server_text(
              sessions,
              text_search_query,
              "$1::tsquery::text",
              ts_query_to_string,
            )

          // Assert
          actual_value
          |> be_equal("")
          |> or_fail_with("Expected the server's text the empty text")
        }),
        // The geometric types.
        it("gives the server's text (1.5,2) of a point", fn(sessions) {
          // Act
          let actual_value =
            Point(1.5, 2.0)
            |> should
            |> match_server_text(
              sessions,
              point,
              "$1::point::text",
              point_to_string,
            )

          // Assert
          actual_value
          |> be_equal("(1.5,2)")
          |> or_fail_with("Expected the server's text (1.5,2)")
        }),
        it("gives the server's text (0.1,-0) of a point", fn(sessions) {
          // Act
          let actual_value =
            Point(0.1, -0.0)
            |> should
            |> match_server_text(
              sessions,
              point,
              "$1::point::text",
              point_to_string,
            )

          // Assert
          actual_value
          |> be_equal("(0.1,-0)")
          |> or_fail_with("Expected the server's text (0.1,-0)")
        }),
        it(
          "gives the server's text (1e+15,100000000000000) of a point",
          fn(sessions) {
            // Act
            let actual_value =
              Point(1.0e15, 1.0e14)
              |> should
              |> match_server_text(
                sessions,
                point,
                "$1::point::text",
                point_to_string,
              )

            // Assert
            actual_value
            |> be_equal("(1e+15,100000000000000)")
            |> or_fail_with(
              "Expected the server's text (1e+15,100000000000000)",
            )
          },
        ),
        it("gives the server's text (0.0001,1e-05) of a point", fn(sessions) {
          // Act
          let actual_value =
            Point(0.0001, 1.0e-5)
            |> should
            |> match_server_text(
              sessions,
              point,
              "$1::point::text",
              point_to_string,
            )

          // Assert
          actual_value
          |> be_equal("(0.0001,1e-05)")
          |> or_fail_with("Expected the server's text (0.0001,1e-05)")
        }),
        it(
          "gives the server's text (123456789012345.6,0.00012345) of a point",
          fn(sessions) {
            // Act
            let actual_value =
              Point(123_456_789_012_345.6, 0.00012345)
              |> should
              |> match_server_text(
                sessions,
                point,
                "$1::point::text",
                point_to_string,
              )

            // Assert
            actual_value
            |> be_equal("(123456789012345.6,0.00012345)")
            |> or_fail_with(
              "Expected the server's text (123456789012345.6,0.00012345)",
            )
          },
        ),
        it("gives the server's text (1.5e+300,5e-324) of a point", fn(sessions) {
          // Act
          let actual_value =
            Point(1.5e300, 5.0e-324)
            |> should
            |> match_server_text(
              sessions,
              point,
              "$1::point::text",
              point_to_string,
            )

          // Assert
          actual_value
          |> be_equal("(1.5e+300,5e-324)")
          |> or_fail_with("Expected the server's text (1.5e+300,5e-324)")
        }),
        it(
          "gives the server's text (1.7976931348623157e+308,1.2345678901234567e+19) of a point",
          fn(sessions) {
            // Act
            let actual_value =
              Point(1.7976931348623157e308, 1.2345678901234567e19)
              |> should
              |> match_server_text(
                sessions,
                point,
                "$1::point::text",
                point_to_string,
              )

            // Assert
            actual_value
            |> be_equal("(1.7976931348623157e+308,1.2345678901234567e+19)")
            |> or_fail_with(
              "Expected the server's text (1.7976931348623157e+308,1.2345678901234567e+19)",
            )
          },
        ),
        it("gives the server's text (100,1e+16) of a point", fn(sessions) {
          // Act
          let actual_value =
            Point(100.0, 1.0e16)
            |> should
            |> match_server_text(
              sessions,
              point,
              "$1::point::text",
              point_to_string,
            )

          // Assert
          actual_value
          |> be_equal("(100,1e+16)")
          |> or_fail_with("Expected the server's text (100,1e+16)")
        }),
        it("gives the server's text {1,-1,0.5} of a line", fn(sessions) {
          // Act
          let actual_value =
            Line(1.0, -1.0, 0.5)
            |> should
            |> match_server_text(
              sessions,
              line,
              "$1::line::text",
              line_to_string,
            )

          // Assert
          actual_value
          |> be_equal("{1,-1,0.5}")
          |> or_fail_with("Expected the server's text {1,-1,0.5}")
        }),
        it(
          "gives the server's text [(0,0),(1,1)] of a line segment",
          fn(sessions) {
            // Act
            let actual_value =
              LineSegment(Point(0.0, 0.0), Point(1.0, 1.0))
              |> should
              |> match_server_text(
                sessions,
                line_segment,
                "$1::lseg::text",
                line_segment_to_string,
              )

            // Assert
            actual_value
            |> be_equal("[(0,0),(1,1)]")
            |> or_fail_with("Expected the server's text [(0,0),(1,1)]")
          },
        ),
        it("gives the server's text (2,3),(0,1) of a box", fn(sessions) {
          // Act
          let actual_value =
            Box(upper_right: Point(2.0, 3.0), lower_left: Point(0.0, 1.0))
            |> should
            |> match_server_text(sessions, box, "$1::box::text", box_to_string)

          // Assert
          actual_value
          |> be_equal("(2,3),(0,1)")
          |> or_fail_with("Expected the server's text (2,3),(0,1)")
        }),
        it("gives the server's text [(0,0),(1,1)] of a path", fn(sessions) {
          // Act
          let actual_value =
            Path(open: True, points: [Point(0.0, 0.0), Point(1.0, 1.0)])
            |> should
            |> match_server_text(
              sessions,
              path,
              "$1::path::text",
              path_to_string,
            )

          // Assert
          actual_value
          |> be_equal("[(0,0),(1,1)]")
          |> or_fail_with("Expected the server's text [(0,0),(1,1)]")
        }),
        it(
          "gives the server's text ((0,0),(1,1),(1,0)) of a path",
          fn(sessions) {
            // Act
            let actual_value =
              Path(open: False, points: [
                Point(0.0, 0.0),
                Point(1.0, 1.0),
                Point(1.0, 0.0),
              ])
              |> should
              |> match_server_text(
                sessions,
                path,
                "$1::path::text",
                path_to_string,
              )

            // Assert
            actual_value
            |> be_equal("((0,0),(1,1),(1,0))")
            |> or_fail_with("Expected the server's text ((0,0),(1,1),(1,0))")
          },
        ),
        it(
          "gives the server's text ((0,0),(1,1),(1,0)) of a polygon",
          fn(sessions) {
            // Act
            let actual_value =
              Polygon([Point(0.0, 0.0), Point(1.0, 1.0), Point(1.0, 0.0)])
              |> should
              |> match_server_text(
                sessions,
                polygon,
                "$1::polygon::text",
                polygon_to_string,
              )

            // Assert
            actual_value
            |> be_equal("((0,0),(1,1),(1,0))")
            |> or_fail_with("Expected the server's text ((0,0),(1,1),(1,0))")
          },
        ),
        it("gives the server's text <(1,2),3> of a circle", fn(sessions) {
          // Act
          let actual_value =
            Circle(Point(1.0, 2.0), 3.0)
            |> should
            |> match_server_text(
              sessions,
              circle,
              "$1::circle::text",
              circle_to_string,
            )

          // Assert
          actual_value
          |> be_equal("<(1,2),3>")
          |> or_fail_with("Expected the server's text <(1,2),3>")
        }),
        // The vectors.
        it(
          "gives the server's text [1,2.5,0.1,1e+06,-0] of a vector",
          fn(sessions) {
            // Act
            let actual_value = list_to_vector([1.0, 2.5, 0.1, 1.0e6, -0.0])

            // Assert
            actual_value
            |> should
            |> be_ok()
            |> match_server_text(
              sessions,
              codec.vector,
              "$1::vector::text",
              vector_to_string,
            )
            |> be_equal("[1,2.5,0.1,1e+06,-0]")
            |> or_fail_with("Expected the server's text [1,2.5,0.1,1e+06,-0]")
          },
        ),
        it(
          "gives the server's text [123456,1.234567e+06,1e-05,0.0001] of a vector",
          fn(sessions) {
            // Act
            let actual_value =
              list_to_vector([123_456.0, 1_234_567.0, 1.0e-5, 0.0001])

            // Assert
            actual_value
            |> should
            |> be_ok()
            |> match_server_text(
              sessions,
              codec.vector,
              "$1::vector::text",
              vector_to_string,
            )
            |> be_equal("[123456,1.234567e+06,1e-05,0.0001]")
            |> or_fail_with(
              "Expected the server's text [123456,1.234567e+06,1e-05,0.0001]",
            )
          },
        ),
        it(
          "gives the server's text [3.4028235e+38,1.6777216e+07,0.3,1e-45] of a vector",
          fn(sessions) {
            // Act
            let actual_value =
              list_to_vector([3.4028234663852886e38, 16_777_217.0, 0.3, 1.0e-45])

            // Assert
            actual_value
            |> should
            |> be_ok()
            |> match_server_text(
              sessions,
              codec.vector,
              "$1::vector::text",
              vector_to_string,
            )
            |> be_equal("[3.4028235e+38,1.6777216e+07,0.3,1e-45]")
            |> or_fail_with(
              "Expected the server's text [3.4028235e+38,1.6777216e+07,0.3,1e-45]",
            )
          },
        ),
        it("gives the server's text [2.0971522e+06] of a vector", fn(sessions) {
          // Act
          let actual_value = list_to_vector([2_097_152.25])

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> match_server_text(
            sessions,
            codec.vector,
            "$1::vector::text",
            vector_to_string,
          )
          |> be_equal("[2.0971522e+06]")
          |> or_fail_with("Expected the server's text [2.0971522e+06]")
        }),
        it(
          "gives the server's text [1,2.5,0.099975586,65504] of a half vector",
          fn(sessions) {
            // Act
            let actual_value = list_to_half_vector([1.0, 2.5, 0.1, 65_504.0])

            // Assert
            actual_value
            |> should
            |> be_ok()
            |> match_server_text(
              sessions,
              half_vector,
              "$1::halfvec::text",
              half_vector_to_string,
            )
            |> be_equal("[1,2.5,0.099975586,65504]")
            |> or_fail_with(
              "Expected the server's text [1,2.5,0.099975586,65504]",
            )
          },
        ),
        it(
          "gives the server's text [0.30004883] of a half vector",
          fn(sessions) {
            // Act
            let actual_value = list_to_half_vector([0.3])

            // Assert
            actual_value
            |> should
            |> be_ok()
            |> match_server_text(
              sessions,
              half_vector,
              "$1::halfvec::text",
              half_vector_to_string,
            )
            |> be_equal("[0.30004883]")
            |> or_fail_with("Expected the server's text [0.30004883]")
          },
        ),
        it(
          "gives the server's text {1:1.5,3:2}/5 of a sparse vector",
          fn(sessions) {
            // Act
            let actual_value =
              dict_to_sparse_vector(5, from_list([#(0, 1.5), #(2, 2.0)]))

            // Assert
            actual_value
            |> should
            |> be_ok()
            |> match_server_text(
              sessions,
              sparse_vector,
              "$1::sparsevec::text",
              sparse_vector_to_string,
            )
            |> be_equal("{1:1.5,3:2}/5")
            |> or_fail_with("Expected the server's text {1:1.5,3:2}/5")
          },
        ),
        it("gives the server's text {}/3 of a sparse vector", fn(sessions) {
          // Act
          let actual_value = dict_to_sparse_vector(3, new())

          // Assert
          actual_value
          |> should
          |> be_ok()
          |> match_server_text(
            sessions,
            sparse_vector,
            "$1::sparsevec::text",
            sparse_vector_to_string,
          )
          |> be_equal("{}/3")
          |> or_fail_with("Expected the server's text {}/3")
        }),
      ])
    }),
  )
}
