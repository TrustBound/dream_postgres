//// The text forms of the values against PostgreSQL 16 to 19. Each test
//// writes a Gleam value as `$1` and checks that the server's text of it
//// is the text that the value's `to_string` function gives.

import dream_postgres/codec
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
import dream_test/context
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit_context.{before_all, describe, group, it}
import fixtures/probe_sessions
import fixtures/server_versions
import fixtures/text_form_elements.{infinite_date_text, network_address_text}
import gleam/function.{identity}
import gleam/int
import gleam/list
import gleam/time/calendar.{Date, January}
import matchers/match_server_text.{match_server_text}

/// The text form tests on each driver server.
pub fn tests() -> TestSuite {
  describe(
    "text forms on PostgreSQL 16 to 19",
    context.setup(probe_sessions.start, teardown: probe_sessions.stop),
    list.map(server_versions.all(), fn(version) {
      group(server_versions.group_name(version), [
        before_all(probe_sessions.choose_version(version)),
        // The intervals.
        it(
          "gives the server's text 1 year 2 mons 3 days 01:02:03.000004 of an interval",
          fn(sessions) {
            // Act and assert
            Interval(months: 14, days: 3, microseconds: 3_723_000_004)
            |> should
            |> match_server_text(
              sessions,
              codec.interval,
              "$1::interval::text",
              interval_to_string,
            )
            |> be_equal("1 year 2 mons 3 days 01:02:03.000004")
            |> or_fail_with(
              "Expected the server's text 1 year 2 mons 3 days 01:02:03.000004",
            )
          },
        ),
        it(
          "gives the server's text -1 mons +2 days of an interval",
          fn(sessions) {
            // Act and assert
            Interval(months: -1, days: 2, microseconds: 0)
            |> should
            |> match_server_text(
              sessions,
              codec.interval,
              "$1::interval::text",
              interval_to_string,
            )
            |> be_equal("-1 mons +2 days")
            |> or_fail_with("Expected the server's text -1 mons +2 days")
          },
        ),
        it(
          "gives the server's text 1 mon -2 days -03:00:00 of an interval",
          fn(sessions) {
            // Act and assert
            Interval(months: 1, days: -2, microseconds: -10_800_000_000)
            |> should
            |> match_server_text(
              sessions,
              codec.interval,
              "$1::interval::text",
              interval_to_string,
            )
            |> be_equal("1 mon -2 days -03:00:00")
            |> or_fail_with(
              "Expected the server's text 1 mon -2 days -03:00:00",
            )
          },
        ),
        it(
          "gives the server's text -1 days +03:00:00 of an interval",
          fn(sessions) {
            // Act and assert
            Interval(months: 0, days: -1, microseconds: 10_800_000_000)
            |> should
            |> match_server_text(
              sessions,
              codec.interval,
              "$1::interval::text",
              interval_to_string,
            )
            |> be_equal("-1 days +03:00:00")
            |> or_fail_with("Expected the server's text -1 days +03:00:00")
          },
        ),
        it(
          "gives the server's text -1 years -2 mons of an interval",
          fn(sessions) {
            // Act and assert
            Interval(months: -14, days: 0, microseconds: 0)
            |> should
            |> match_server_text(
              sessions,
              codec.interval,
              "$1::interval::text",
              interval_to_string,
            )
            |> be_equal("-1 years -2 mons")
            |> or_fail_with("Expected the server's text -1 years -2 mons")
          },
        ),
        it("gives the server's text 1 year 1 day of an interval", fn(sessions) {
          // Act and assert
          Interval(months: 12, days: 1, microseconds: 0)
          |> should
          |> match_server_text(
            sessions,
            codec.interval,
            "$1::interval::text",
            interval_to_string,
          )
          |> be_equal("1 year 1 day")
          |> or_fail_with("Expected the server's text 1 year 1 day")
        }),
        it("gives the server's text 00:00:00 of an interval", fn(sessions) {
          // Act and assert
          Interval(months: 0, days: 0, microseconds: 0)
          |> should
          |> match_server_text(
            sessions,
            codec.interval,
            "$1::interval::text",
            interval_to_string,
          )
          |> be_equal("00:00:00")
          |> or_fail_with("Expected the server's text 00:00:00")
        }),
        it("gives the server's text 00:00:00.5 of an interval", fn(sessions) {
          // Act and assert
          Interval(months: 0, days: 0, microseconds: 500_000)
          |> should
          |> match_server_text(
            sessions,
            codec.interval,
            "$1::interval::text",
            interval_to_string,
          )
          |> be_equal("00:00:00.5")
          |> or_fail_with("Expected the server's text 00:00:00.5")
        }),
        it(
          "gives the server's text -00:00:00.000001 of an interval",
          fn(sessions) {
            // Act and assert
            Interval(months: 0, days: 0, microseconds: -1)
            |> should
            |> match_server_text(
              sessions,
              codec.interval,
              "$1::interval::text",
              interval_to_string,
            )
            |> be_equal("-00:00:00.000001")
            |> or_fail_with("Expected the server's text -00:00:00.000001")
          },
        ),
        it("gives the server's text 100:00:00 of an interval", fn(sessions) {
          // Act and assert
          Interval(months: 0, days: 0, microseconds: 360_000_000_000)
          |> should
          |> match_server_text(
            sessions,
            codec.interval,
            "$1::interval::text",
            interval_to_string,
          )
          |> be_equal("100:00:00")
          |> or_fail_with("Expected the server's text 100:00:00")
        }),
        // The ranges.
        it("gives the server's text [1,10) of an int4range", fn(sessions) {
          // Act and assert
          Range(lower: Inclusive(1), upper: Exclusive(10))
          |> should
          |> match_server_text(
            sessions,
            codec.range(codec.int),
            "$1::int4range::text",
            range_to_string(_, int.to_string),
          )
          |> be_equal("[1,10)")
          |> or_fail_with("Expected the server's text [1,10)")
        }),
        it("gives the server's text (,5) of an int4range", fn(sessions) {
          // Act and assert
          Range(lower: Unbounded, upper: Exclusive(5))
          |> should
          |> match_server_text(
            sessions,
            codec.range(codec.int),
            "$1::int4range::text",
            range_to_string(_, int.to_string),
          )
          |> be_equal("(,5)")
          |> or_fail_with("Expected the server's text (,5)")
        }),
        it("gives the server's text (,) of an int4range", fn(sessions) {
          // Act and assert
          Range(lower: Unbounded, upper: Unbounded)
          |> should
          |> match_server_text(
            sessions,
            codec.range(codec.int),
            "$1::int4range::text",
            range_to_string(_, int.to_string),
          )
          |> be_equal("(,)")
          |> or_fail_with("Expected the server's text (,)")
        }),
        it("gives the server's text empty of an int4range", fn(sessions) {
          // Act and assert
          EmptyRange
          |> should
          |> match_server_text(
            sessions,
            codec.range(codec.int),
            "$1::int4range::text",
            range_to_string(_, int.to_string),
          )
          |> be_equal("empty")
          |> or_fail_with("Expected the server's text empty")
        }),
        it(
          "gives the server's text [\"a b\",\"c,d\") of a text range",
          fn(sessions) {
            // Act and assert
            Range(lower: Inclusive("a b"), upper: Exclusive("c,d"))
            |> should
            |> match_server_text(
              sessions,
              codec.range(codec.text),
              "$1::pg_temp.probe_word_range::text",
              range_to_string(_, identity),
            )
            |> be_equal("[\"a b\",\"c,d\")")
            |> or_fail_with("Expected the server's text [\"a b\",\"c,d\")")
          },
        ),
        it("gives the server's text (\"\",x] of a text range", fn(sessions) {
          // Act and assert
          Range(lower: Exclusive(""), upper: Inclusive("x"))
          |> should
          |> match_server_text(
            sessions,
            codec.range(codec.text),
            "$1::pg_temp.probe_word_range::text",
            range_to_string(_, identity),
          )
          |> be_equal("(\"\",x]")
          |> or_fail_with("Expected the server's text (\"\",x]")
        }),
        it(
          "gives the server's text [\"b\\\\s\",\"q\"\"t\"] of a text range",
          fn(sessions) {
            // Act and assert
            Range(lower: Inclusive("b\\s"), upper: Inclusive("q\"t"))
            |> should
            |> match_server_text(
              sessions,
              codec.range(codec.text),
              "$1::pg_temp.probe_word_range::text",
              range_to_string(_, identity),
            )
            |> be_equal("[\"b\\\\s\",\"q\"\"t\"]")
            |> or_fail_with(
              "Expected the server's text [\"b\\\\s\",\"q\"\"t\"]",
            )
          },
        ),
        it(
          "gives the server's text [\"(p\",\"[q\") of a text range",
          fn(sessions) {
            // Act and assert
            Range(lower: Inclusive("(p"), upper: Exclusive("[q"))
            |> should
            |> match_server_text(
              sessions,
              codec.range(codec.text),
              "$1::pg_temp.probe_word_range::text",
              range_to_string(_, identity),
            )
            |> be_equal("[\"(p\",\"[q\")")
            |> or_fail_with("Expected the server's text [\"(p\",\"[q\")")
          },
        ),
        it(
          "gives the server's text [\"a)\",\"a]\") of a text range",
          fn(sessions) {
            // Act and assert
            Range(lower: Inclusive("a)"), upper: Exclusive("a]"))
            |> should
            |> match_server_text(
              sessions,
              codec.range(codec.text),
              "$1::pg_temp.probe_word_range::text",
              range_to_string(_, identity),
            )
            |> be_equal("[\"a)\",\"a]\")")
            |> or_fail_with("Expected the server's text [\"a)\",\"a]\")")
          },
        ),
        it(
          "gives the server's text [\"tab\there\",zz) of a text range",
          fn(sessions) {
            // Act and assert
            Range(lower: Inclusive("tab\there"), upper: Exclusive("zz"))
            |> should
            |> match_server_text(
              sessions,
              codec.range(codec.text),
              "$1::pg_temp.probe_word_range::text",
              range_to_string(_, identity),
            )
            |> be_equal("[\"tab\there\",zz)")
            |> or_fail_with("Expected the server's text [\"tab\there\",zz)")
          },
        ),
        it(
          "gives the server's text [\"line\nend\",zz) of a text range",
          fn(sessions) {
            // Act and assert
            Range(lower: Inclusive("line\nend"), upper: Exclusive("zz"))
            |> should
            |> match_server_text(
              sessions,
              codec.range(codec.text),
              "$1::pg_temp.probe_word_range::text",
              range_to_string(_, identity),
            )
            |> be_equal("[\"line\nend\",zz)")
            |> or_fail_with("Expected the server's text [\"line\nend\",zz)")
          },
        ),
        it("gives the server's text [plain,) of a text range", fn(sessions) {
          // Act and assert
          Range(lower: Inclusive("plain"), upper: Unbounded)
          |> should
          |> match_server_text(
            sessions,
            codec.range(codec.text),
            "$1::pg_temp.probe_word_range::text",
            range_to_string(_, identity),
          )
          |> be_equal("[plain,)")
          |> or_fail_with("Expected the server's text [plain,)")
        }),
        it(
          "gives the server's text [-infinity,2024-01-01) of a daterange",
          fn(sessions) {
            // Act and assert
            Range(
              lower: Inclusive(NegativeInfinity),
              upper: Exclusive(Finite(Date(2024, January, 1))),
            )
            |> should
            |> match_server_text(
              sessions,
              codec.range(codec.date_or_infinite),
              "$1::daterange::text",
              range_to_string(_, infinite_date_text),
            )
            |> be_equal("[-infinity,2024-01-01)")
            |> or_fail_with("Expected the server's text [-infinity,2024-01-01)")
          },
        ),
        it(
          "gives the server's text [2024-01-01,infinity) of a daterange",
          fn(sessions) {
            // Act and assert
            Range(
              lower: Inclusive(Finite(Date(2024, January, 1))),
              upper: Exclusive(PositiveInfinity),
            )
            |> should
            |> match_server_text(
              sessions,
              codec.range(codec.date_or_infinite),
              "$1::daterange::text",
              range_to_string(_, infinite_date_text),
            )
            |> be_equal("[2024-01-01,infinity)")
            |> or_fail_with("Expected the server's text [2024-01-01,infinity)")
          },
        ),
        // The row version places and the IP addresses.
        it("gives the server's text (0,1) of a tid", fn(sessions) {
          // Act and assert
          Tid(block: 0, offset: 1)
          |> should
          |> match_server_text(
            sessions,
            codec.tid,
            "$1::tid::text",
            tid_to_string,
          )
          |> be_equal("(0,1)")
          |> or_fail_with("Expected the server's text (0,1)")
        }),
        it("gives the server's text (4294967295,65535) of a tid", fn(sessions) {
          // Act and assert
          Tid(block: 4_294_967_295, offset: 65_535)
          |> should
          |> match_server_text(
            sessions,
            codec.tid,
            "$1::tid::text",
            tid_to_string,
          )
          |> be_equal("(4294967295,65535)")
          |> or_fail_with("Expected the server's text (4294967295,65535)")
        }),
        it("gives the server's text 192.168.0.1 of an IP address", fn(sessions) {
          // Act and assert
          IpNetwork(Ipv4(192, 168, 0, 1), 32)
          |> should
          |> match_server_text(
            sessions,
            codec.ip_network,
            "host($1::inet)",
            network_address_text,
          )
          |> be_equal("192.168.0.1")
          |> or_fail_with("Expected the server's text 192.168.0.1")
        }),
        it("gives the server's text ::1 of an IP address", fn(sessions) {
          // Act and assert
          IpNetwork(Ipv6(0, 0, 0, 0, 0, 0, 0, 1), 128)
          |> should
          |> match_server_text(
            sessions,
            codec.ip_network,
            "host($1::inet)",
            network_address_text,
          )
          |> be_equal("::1")
          |> or_fail_with("Expected the server's text ::1")
        }),
        it("gives the server's text 2001:db8::1 of an IP address", fn(sessions) {
          // Act and assert
          IpNetwork(Ipv6(0x2001, 0xdb8, 0, 0, 0, 0, 0, 1), 128)
          |> should
          |> match_server_text(
            sessions,
            codec.ip_network,
            "host($1::inet)",
            network_address_text,
          )
          |> be_equal("2001:db8::1")
          |> or_fail_with("Expected the server's text 2001:db8::1")
        }),
        it(
          "gives the server's text ::ffff:1.2.3.4 of an IP address",
          fn(sessions) {
            // Act and assert
            IpNetwork(Ipv6(0, 0, 0, 0, 0, 0xffff, 0x0102, 0x0304), 128)
            |> should
            |> match_server_text(
              sessions,
              codec.ip_network,
              "host($1::inet)",
              network_address_text,
            )
            |> be_equal("::ffff:1.2.3.4")
            |> or_fail_with("Expected the server's text ::ffff:1.2.3.4")
          },
        ),
        it(
          "gives the server's text 2001:db8:1:2:3:4:5:6 of an IP address",
          fn(sessions) {
            // Act and assert
            IpNetwork(Ipv6(0x2001, 0xdb8, 1, 2, 3, 4, 5, 6), 128)
            |> should
            |> match_server_text(
              sessions,
              codec.ip_network,
              "host($1::inet)",
              network_address_text,
            )
            |> be_equal("2001:db8:1:2:3:4:5:6")
            |> or_fail_with("Expected the server's text 2001:db8:1:2:3:4:5:6")
          },
        ),
        // The text search types.
        it(
          "gives the server's text 'a':1A,2B,3C,4 'b' 'back\\\\slash':5 'it''s' of a tsvector",
          fn(sessions) {
            // Act and assert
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
              codec.text_search_vector,
              "$1::tsvector::text",
              ts_vector_to_string,
            )
            |> be_equal("'a':1A,2B,3C,4 'b' 'back\\\\slash':5 'it''s'")
            |> or_fail_with(
              "Expected the server's text 'a':1A,2B,3C,4 'b' 'back\\\\slash':5 'it''s'",
            )
          },
        ),
        it("gives the server's text the empty text of a tsvector", fn(sessions) {
          // Act and assert
          []
          |> should
          |> match_server_text(
            sessions,
            codec.text_search_vector,
            "$1::tsvector::text",
            ts_vector_to_string,
          )
          |> be_equal("")
          |> or_fail_with("Expected the server's text the empty text")
        }),
        it("gives the server's text 'a' & 'b' | 'c' of a tsquery", fn(sessions) {
          // Act and assert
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
            codec.text_search_query,
            "$1::tsquery::text",
            ts_query_to_string,
          )
          |> be_equal("'a' & 'b' | 'c'")
          |> or_fail_with("Expected the server's text 'a' & 'b' | 'c'")
        }),
        it(
          "gives the server's text ( 'a' | 'b' ) & 'c' of a tsquery",
          fn(sessions) {
            // Act and assert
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
              codec.text_search_query,
              "$1::tsquery::text",
              ts_query_to_string,
            )
            |> be_equal("( 'a' | 'b' ) & 'c'")
            |> or_fail_with("Expected the server's text ( 'a' | 'b' ) & 'c'")
          },
        ),
        it("gives the server's text !( 'a' & 'b' ) of a tsquery", fn(sessions) {
          // Act and assert
          Not(And(
            Term(word: "a", weights: [], prefix: False),
            Term(word: "b", weights: [], prefix: False),
          ))
          |> should
          |> match_server_text(
            sessions,
            codec.text_search_query,
            "$1::tsquery::text",
            ts_query_to_string,
          )
          |> be_equal("!( 'a' & 'b' )")
          |> or_fail_with("Expected the server's text !( 'a' & 'b' )")
        }),
        it("gives the server's text !!'a' of a tsquery", fn(sessions) {
          // Act and assert
          Not(Not(Term(word: "a", weights: [], prefix: False)))
          |> should
          |> match_server_text(
            sessions,
            codec.text_search_query,
            "$1::tsquery::text",
            ts_query_to_string,
          )
          |> be_equal("!!'a'")
          |> or_fail_with("Expected the server's text !!'a'")
        }),
        it(
          "gives the server's text 'a' <-> ( 'b' <-> 'c' ) of a tsquery",
          fn(sessions) {
            // Act and assert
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
              codec.text_search_query,
              "$1::tsquery::text",
              ts_query_to_string,
            )
            |> be_equal("'a' <-> ( 'b' <-> 'c' )")
            |> or_fail_with(
              "Expected the server's text 'a' <-> ( 'b' <-> 'c' )",
            )
          },
        ),
        it(
          "gives the server's text 'a' <-> 'b' <-> 'c' of a tsquery",
          fn(sessions) {
            // Act and assert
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
              codec.text_search_query,
              "$1::tsquery::text",
              ts_query_to_string,
            )
            |> be_equal("'a' <-> 'b' <-> 'c'")
            |> or_fail_with("Expected the server's text 'a' <-> 'b' <-> 'c'")
          },
        ),
        it(
          "gives the server's text ( 'a' & 'b' ) <-> 'c' of a tsquery",
          fn(sessions) {
            // Act and assert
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
              codec.text_search_query,
              "$1::tsquery::text",
              ts_query_to_string,
            )
            |> be_equal("( 'a' & 'b' ) <-> 'c'")
            |> or_fail_with("Expected the server's text ( 'a' & 'b' ) <-> 'c'")
          },
        ),
        it("gives the server's text 'a' <3> 'b' of a tsquery", fn(sessions) {
          // Act and assert
          Phrase(
            distance: 3,
            left: Term(word: "a", weights: [], prefix: False),
            right: Term(word: "b", weights: [], prefix: False),
          )
          |> should
          |> match_server_text(
            sessions,
            codec.text_search_query,
            "$1::tsquery::text",
            ts_query_to_string,
          )
          |> be_equal("'a' <3> 'b'")
          |> or_fail_with("Expected the server's text 'a' <3> 'b'")
        }),
        it("gives the server's text 'a' <0> 'b' of a tsquery", fn(sessions) {
          // Act and assert
          Phrase(
            distance: 0,
            left: Term(word: "a", weights: [], prefix: False),
            right: Term(word: "b", weights: [], prefix: False),
          )
          |> should
          |> match_server_text(
            sessions,
            codec.text_search_query,
            "$1::tsquery::text",
            ts_query_to_string,
          )
          |> be_equal("'a' <0> 'b'")
          |> or_fail_with("Expected the server's text 'a' <0> 'b'")
        }),
        it("gives the server's text 'a':*AB & 'b':D of a tsquery", fn(sessions) {
          // Act and assert
          And(
            Term(word: "a", weights: [WeightB, WeightA], prefix: True),
            Term(word: "b", weights: [WeightD], prefix: False),
          )
          |> should
          |> match_server_text(
            sessions,
            codec.text_search_query,
            "$1::tsquery::text",
            ts_query_to_string,
          )
          |> be_equal("'a':*AB & 'b':D")
          |> or_fail_with("Expected the server's text 'a':*AB & 'b':D")
        }),
        it("gives the server's text 'sup':* of a tsquery", fn(sessions) {
          // Act and assert
          Term(word: "sup", weights: [], prefix: True)
          |> should
          |> match_server_text(
            sessions,
            codec.text_search_query,
            "$1::tsquery::text",
            ts_query_to_string,
          )
          |> be_equal("'sup':*")
          |> or_fail_with("Expected the server's text 'sup':*")
        }),
        it(
          "gives the server's text 'it''s' & 'x\\\\y' of a tsquery",
          fn(sessions) {
            // Act and assert
            And(
              Term(word: "it's", weights: [], prefix: False),
              Term(word: "x\\y", weights: [], prefix: False),
            )
            |> should
            |> match_server_text(
              sessions,
              codec.text_search_query,
              "$1::tsquery::text",
              ts_query_to_string,
            )
            |> be_equal("'it''s' & 'x\\\\y'")
            |> or_fail_with("Expected the server's text 'it''s' & 'x\\\\y'")
          },
        ),
        it("gives the server's text the empty text of a tsquery", fn(sessions) {
          // Act and assert
          EmptyQuery
          |> should
          |> match_server_text(
            sessions,
            codec.text_search_query,
            "$1::tsquery::text",
            ts_query_to_string,
          )
          |> be_equal("")
          |> or_fail_with("Expected the server's text the empty text")
        }),
      ])
    }),
  )
}
