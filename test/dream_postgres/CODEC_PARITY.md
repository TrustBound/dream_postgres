# Codec parity with the pgo fork

`test/driver/PARITY.md` (on the driver branch) lists the 278 test cases of the pgo fork. It sends 157 value cases to the client codecs. This file maps each of these 157 cases to the codec test that holds the same value and direction, or the same edge.

Counts: 92 covered by tests that were there before, 36 covered by new tests, 29 different by design. No case shows a codec bug.

## How to read a row

- A `codec_probe_test.gleam` label runs on each server, PostgreSQL 16 to 19. A `writes` probe sends the value as `$1` and compares the server's text. A `reads` probe reads the server's value of a text and compares the Gleam value.
- Each other label is a unit test against the exact bytes. The text before `›` is the group of the test in its file.
- The new tests are in `codec_parity_test.gleam` and in the parity probes of `codec_probe_test.gleam` (after the comment "The value cases of the pgo fork that the probes above do not hold").
- "Different by design" gives the reason, then the test that shows what the codec does in its place.

## Types with no standard codec

For a type with no standard codec, `codec.custom` reads and writes the text form of the type:

```gleam
codec.custom(
  type_name: "pg_snapshot",
  to_text: fn(text) { text },
  from_text: Ok,
  placeholder: "",
)
```

## The cases

| # | pgo suite | pgo case | result | our test |
| --- | --- | --- | --- | --- |
| 1 | auto_format_SUITE | `column_with_codec` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes ltree top.science.astronomy`; `reads ltree top.science.astronomy` |
| 2 | auto_format_SUITE | `array_without_codec` | new test | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes aclitem[] {dream=r/dream}`; `reads aclitem[] {dream=r/dream}` |
| 3 | auto_format_SUITE | `parameter_without_codec_not_binary` | new test | codec_parity_test.gleam: `types with no built-in codec › int does not take aclitem` |
| 4 | basic_SUITE (group clear) | `exceptions` | covered | time_codecs_test.gleam: `interval › refuses months beyond 32 bits` |
| 5 | basic_SUITE (group clear) | `text_types` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes text hello`; `writes char(3) ab`; `reads char(3) ab`; `writes varchar(5) abc`; `reads varchar(5) abc` |
| 6 | basic_SUITE (group clear) | `json_jsonb` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes json {"b":1,  "a":[1,2]}`; `writes jsonb {"a": 1, "b": 2}`; `reads jsonb {"a": 1, "b": 2}` / codec_test.gleam: `json and jsonb › writes jsonb with its version byte` |
| 7 | basic_SUITE (group clear) | `types` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes int4 0`; `writes int8 9223372036854775807`; `writes text hello`; `writes uuid a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11`; `writes bytea \x0001ff`; `writes float4 1.5`; `writes int4 NULL`; `reads int4 NULL` |
| 8 | basic_SUITE (group clear) | `int4_range` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes int4range [1,10)`; `reads int4range [1,10)`; `writes int4range empty` |
| 9 | basic_SUITE (group clear) | `ts_range` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes tsrange ["2024-01-01 00:00:00","2024-01-02 12:00:00")`; `reads tsrange ["2024-01-01 00:00:00","2024-01-02 12:00:00")` |
| 10 | basic_SUITE (group clear) | `tstz_range` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes tstzrange ["2024-01-01 00:00:00+00",)`; `reads tstzrange ["2024-01-01 00:00:00+00",)` |
| 11 | basic_SUITE (group clear) | `numerics` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes numeric 1234.5600`; `writes int2 -32768`; `writes int4 2147483647`; `writes int8 -9223372036854775808`; `writes float4 1.5`; `writes float8 0.1` |
| 12 | basic_SUITE (group clear) | `hstore` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes hstore "a"=>"1", "b"=>NULL`; `reads hstore "a"=>"1", "b"=>NULL`; `writes hstore "x\"y"=>"back\\slash"` |
| 13 | basic_SUITE (group clear) | `records` | different by design | different by design: an anonymous record has no fields in the catalog, so row.composite cannot check a reader against it; codec.custom reads its text form. Test: codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads ROW(1.5::numeric, 'a')` / codec_parity_test.gleam: `types with no built-in codec › a composite does not take the anonymous record` |
| 14 | basic_SUITE (group clear) | `circle` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes circle <(0.5,0),1.5>`; `reads circle <(0.5,0),1.5>` |
| 15 | basic_SUITE (group clear) | `path` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes path [(0,0),(1,1),(2,0)]`; `writes path ((0,0),(1,1),(2,0))` |
| 16 | basic_SUITE (group clear) | `polygon` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes polygon ((0,0),(1,1),(1,0))`; `reads polygon ((0,0),(1,1),(1,0))` |
| 17 | basic_SUITE (group clear) | `line` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes line {1,-1,0}`; `reads line {1,-1,0}` |
| 18 | basic_SUITE (group clear) | `line_segment` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes lseg [(0,0),(1,1)]`; `reads lseg [(0,0),(1,1)]` |
| 19 | basic_SUITE (group clear) | `tid` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes tid (0,1)`; `writes tid (4294967295,65535)` |
| 20 | basic_SUITE (group clear) | `bit_string` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes bit(8) 10101010`; `writes bit(3) 101`; `writes varbit 10000000000`; `writes varbit ` |
| 21 | basic_SUITE (group clear) | `arrays` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes int4[] {1,NULL,3}`; `writes int8[] {}`; `writes text[] {"a b","c\"d","","NULL","e\\f"}` |
| 22 | basic_SUITE (group clear) | `tsvector` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes tsvector 'a':1A 'cat' 'fat':2,3`; `reads tsvector 'a':1A 'cat' 'fat':2,3`; `writes tsvector ` |
| 23 | basic_SUITE (group clear) | `netmask` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes inet 10.1.2.3/8`; `reads inet 10.1.2.3/8`; `writes cidr 2001:db8::/32` |
| 24 | basic_SUITE (group ssl) | `int4_range` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes int4range [1,10)`; `reads int4range [1,10)` / TLS: connection_test.gleam, as PARITY.md says |
| 25 | basic_SUITE (group ssl) | `exceptions` | covered | time_codecs_test.gleam: `interval › refuses months beyond 32 bits` / TLS: connection_test.gleam |
| 26 | datetime_SUITE (group erl_datetime) | `select` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes timestamp 2024-02-29 13:45:30.123456`; `reads timestamp 2024-02-29 13:45:30.123456`; `writes time 13:45:30.123456`; `reads time 13:45:30.123456` |
| 27 | datetime_SUITE (group erl_datetime) | `insert` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes timestamp 1970-01-01 00:00:00`; `writes time 00:00:00`; `writes time 23:59:59.999999` |
| 28 | datetime_SUITE (group erl_datetime) | `interval` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes interval 1 year 2 mons 3 days 01:02:03.000004`; `reads interval 1 year 2 mons 3 days 01:02:03.000004` |
| 29 | datetime_SUITE (group erl_datetime) | `timestamptz` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes timestamptz 2024-02-29 13:45:30.123456+00`; `reads timestamptz 2024-02-29 13:45:30.123456+00` |
| 30 | datetime_SUITE (group as_integer) | `as_integer` | different by design | different by design: pgo had options for the Erlang form of a timestamp (integer, float, microseconds); codec.timestamp always gives a gleam/time Timestamp. Test: codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes timestamp 1900-01-01 00:00:00.000001` |
| 31 | datetime_SUITE (group as_float) | `as_float` | different by design | different by design: the same as as_integer: there is one Timestamp form. Test: codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes timestamp 1900-01-01 00:00:00.000001` |
| 32 | datetime_SUITE (group as_micro) | `as_micro` | different by design | different by design: the same as as_integer: there is one Timestamp form, at microsecond precision. Test: codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes timestamp 1900-01-01 00:00:00.000001` / time_codecs_test.gleam: `time › rounds nanoseconds to the nearest microsecond` |
| 33 | enum_SUITE | `select` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes pg_temp.probe_mood happy`; `reads pg_temp.probe_mood happy` |
| 34 | enum_SUITE | `insert` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes pg_temp.probe_mood ok`; `reads pg_temp.probe_mood ok` / codec_test.gleam: `enum › refuses a value with no label` |
| 35 | errors_SUITE | `parameter_encode_failed` | different by design | different by design: a Gleam codec has one value type, so an Int for a text parameter does not compile; a value out of range for its type gives an encode error. Test: codec_test.gleam: `int › refuses a value too large for int2` |
| 36 | geometric_SUITE | `select` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes point (1.5,-2)`; `reads point (1.5,-2)` |
| 37 | geometric_SUITE | `insert` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes point (1.5,-2)` / geometry_range_codecs_test.gleam: `geometric types › writes a point` |
| 38 | numeric_SUITE (group fixed) | `default_decode_unchanged` | different by design | different by design: pgo had an option that decodes numeric as text; codec.numeric always reads and writes the exact text, so there is no option to set. Test: codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads numeric 1234.5600` |
| 39 | numeric_SUITE (group fixed) | `decode_scale` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes numeric 1234.5600`; `reads numeric 1234.5600` |
| 40 | numeric_SUITE (group fixed) | `decode_zero_with_scale` | covered | numeric_codec_test.gleam: `reading › reads "0.00"` |
| 41 | numeric_SUITE (group fixed) | `decode_integer` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads numeric 10000` / numeric_codec_test.gleam: `reading › reads "1"` |
| 42 | numeric_SUITE (group fixed) | `decode_negative` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads numeric -0.001` / numeric_codec_test.gleam: `reading › reads "-1"` |
| 43 | numeric_SUITE (group fixed) | `decode_large` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads numeric 123456789012345678901234567890.123456789` / numeric_codec_test.gleam: `reading › reads "12345678901234567890.123456789"` |
| 44 | numeric_SUITE (group fixed) | `decode_small` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads numeric 0.0000000001` / numeric_codec_test.gleam: `reading › reads "0.00000000000000000001"` |
| 45 | numeric_SUITE (group fixed) | `decode_special` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads numeric NaN`; `reads numeric Infinity`; `reads numeric -Infinity` |
| 46 | numeric_SUITE (group fixed) | `decode_null` | covered | codec_test.gleam: `nullable › reads NULL as None` / numeric_codec_test.gleam: `refusing bytes › refuses NULL` |
| 47 | numeric_SUITE (group fixed) | `decode_array` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads numeric[] {1.50,NULL,NaN}` |
| 48 | numeric_SUITE (group fixed) | `decode_map_rows` | different by design | different by design: pgo could give rows as maps; a row reader reads each column by its codec, so the shape of a row does not change a numeric value. Test: codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads numeric 1234.5600` |
| 49 | numeric_SUITE (group fixed) | `decode_other_types_unchanged` | different by design | different by design: pgo had an option that decodes numeric as text; codec.numeric always reads and writes the exact text, so there is no option to set. Other types have their own codecs. Test: codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads int4 0`; `reads float8 0.1` |
| 50 | numeric_SUITE (group fixed) | `decode_domain` | new test | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes pg_temp.probe_price 3.10`; `reads pg_temp.probe_price 3.10` |
| 51 | numeric_SUITE (group fixed) | `option_false` | different by design | different by design: pgo had an option that decodes numeric as text; codec.numeric always reads and writes the exact text, so there is no option to set. |
| 52 | numeric_SUITE (group fixed) | `pool_default_option` | different by design | different by design: pgo had an option that decodes numeric as text; codec.numeric always reads and writes the exact text, so there is no option to set. |
| 53 | numeric_SUITE (group fixed) | `decode_to_text_negative_zero` | new test | codec_parity_test.gleam: `numeric values › reads a negative zero with no digits as 0` |
| 54 | numeric_SUITE (group fixed) | `param_text` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes numeric 1234.5600` |
| 55 | numeric_SUITE (group fixed) | `param_text_scale` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes numeric(10,2) 3.10` |
| 56 | numeric_SUITE (group fixed) | `param_text_special` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes numeric NaN`; `writes numeric Infinity`; `writes numeric -Infinity` |
| 57 | numeric_SUITE (group fixed) | `param_text_underscore` | covered | numeric_codec_test.gleam: `writing › writes "1_000_000"`; `writing › writes "1_2.3_4e1_0"` |
| 58 | numeric_SUITE (group fixed) | `param_text_malformed` | covered | numeric_codec_test.gleam: `refusing texts › refuses "12a"`; `refusing texts › refuses "1.2.3"` |
| 59 | numeric_SUITE (group fixed) | `param_float_unchanged` | different by design | different by design: codec.numeric takes only the exact text; a Float parameter goes to a float column with codec.float. Test: numeric_codec_test.gleam: `codec › refuses int4` |
| 60 | numeric_SUITE (group fixed) | `param_integer_unchanged` | different by design | different by design: codec.numeric takes only the exact text; an Int parameter goes to an integer column with codec.int. Test: numeric_codec_test.gleam: `codec › refuses int4` |
| 61 | numeric_SUITE (group fixed) | `param_text_to_text_column` | different by design | different by design: codec.numeric takes only numeric; a text column takes the String with codec.text. Test: numeric_codec_test.gleam: `codec › refuses int4` / codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes text hello` |
| 62 | numeric_SUITE (group versions) | `random_decode` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads numeric 0`; `reads numeric 1234.5600`; `reads numeric -0.001`; `reads numeric 123456789012345678901234567890.123456789` / fixed values on each version, in place of random values |
| 63 | numeric_SUITE (group versions) | `random_encode` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes numeric 0`; `writes numeric 1234.5600`; `writes numeric -0.001`; `writes numeric 123456789012345678901234567890.123456789` / fixed values on each version |
| 64 | type_fixes_SUITE | `numrange` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads numrange [1.5,2.50]` |
| 65 | type_fixes_SUITE | `time_24` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads time 24:00:00` |
| 66 | type_fixes_SUITE | `timetz_24` | new test | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes timetz 24:00:00+00`; `reads timetz 24:00:00+00` |
| 67 | type_fixes_SUITE | `interval_negative` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads interval -1 mons -2 days -00:00:03` |
| 68 | type_fixes_SUITE | `interval_over_24_hours` | new test | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes interval 25:00:00`; `reads interval 25:00:00` |
| 69 | type_fixes_SUITE | `interval_infinity` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads interval infinity`; `reads interval -infinity`; `refuses to read interval infinity` / PostgreSQL 17 to 19 |
| 70 | type_fixes_SUITE | `date_infinity` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads date infinity`; `reads date -infinity`; `refuses to read date infinity` |
| 71 | type_support_SUITE (group pgvector) | `vector_decode` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads vector [1,2.5,-3]`; `reads vector [0.1]` |
| 72 | type_support_SUITE (group pgvector) | `vector_encode` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes vector [1,2.5,-3]`; `writes vector [0.1]` |
| 73 | type_support_SUITE (group pgvector) | `halfvec_decode` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads halfvec [1,2.5,-3]`; `reads halfvec [65504]` |
| 74 | type_support_SUITE (group pgvector) | `halfvec_encode` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes halfvec [1,2.5,-3]`; `writes halfvec [65504]` |
| 75 | type_support_SUITE (group pgvector) | `sparsevec_decode` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads sparsevec {1:1.5,3:-2}/5`; `reads sparsevec {}/3` |
| 76 | type_support_SUITE (group pgvector) | `sparsevec_encode` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes sparsevec {1:1.5,3:-2}/5`; `writes sparsevec {}/3` |
| 77 | type_support_SUITE (group pgvector) | `sparsevec_unsorted_encode` | covered | text_search_vector_codecs_test.gleam: `vector codecs › writes a sparse vector` / a SparseVector holds a Dict, so an unsorted input is written sorted |
| 78 | type_support_SUITE (group pgvector) | `vector_array` | new test | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes vector[] {"[1,2,3]","[4,5,6]"}`; `reads vector[] {"[1,2,3]","[4,5,6]"}` |
| 79 | type_support_SUITE (group pgvector) | `vector_bad_terms` | covered | text_search_vector_codecs_test.gleam: `vector values › refuses a vector of no floats`; `vector values › refuses a float larger than a float4`; `vector values › refuses a vector of more than 16000 floats` |
| 80 | type_support_SUITE (group pgvector) | `vector_domain` | new test | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes pg_temp.probe_embedding [1,2,3]`; `reads pg_temp.probe_embedding [1,2,3]` |
| 81 | type_support_SUITE (group ltree) | `ltree_decode` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads ltree top.science.astronomy` |
| 82 | type_support_SUITE (group ltree) | `ltree_encode` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes ltree top.science.astronomy` |
| 83 | type_support_SUITE (group ltree) | `lquery_round_trip` | new test | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes lquery top.*`; `reads lquery top.*` |
| 84 | type_support_SUITE (group ltree) | `ltxtquery_round_trip` | new test | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes ltxtquery top & sci`; `reads ltxtquery top & sci` |
| 85 | type_support_SUITE (group ltree) | `ltree_array` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes ltree[] {a.b,NULL,c}`; `reads ltree[] {a.b,NULL,c}`; `writes ltree[] {}` |
| 86 | type_support_SUITE (group ltree) | `ltree_bad_terms` | different by design | different by design: a custom codec's from_text decides which texts it refuses. Test: codec_test.gleam: `custom › gives its parser's error` |
| 87 | type_support_SUITE (group numeric_containers) | `numrange_text` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads numrange [1.5,2.50]` |
| 88 | type_support_SUITE (group numeric_containers) | `numrange_default_unchanged` | different by design | different by design: pgo had an option that decodes numeric as text; codec.numeric always reads and writes the exact text, so there is no option to set. Test: codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads numrange [1.5,2.50]` |
| 89 | type_support_SUITE (group numeric_containers) | `numrange_encode_text` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes numrange [1.5,2.50]` |
| 90 | type_support_SUITE (group numeric_containers) | `numrange_encode_bad_text` | new test | codec_parity_test.gleam: `numeric values › refuses a numrange bound that is not a numeric value` |
| 91 | type_support_SUITE (group numeric_containers) | `nummultirange_text` | new test | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes nummultirange {[1.5,2),[3,4)}`; `reads nummultirange {[1.5,2),[3,4)}` |
| 92 | type_support_SUITE (group numeric_containers) | `composite_text` | new test | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads pg_temp.probe_line_item (12.50,3)` |
| 93 | type_support_SUITE (group numeric_containers) | `composite_default_unchanged` | different by design | different by design: pgo had an option that decodes numeric as text; codec.numeric always reads and writes the exact text, so there is no option to set. Test: codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads pg_temp.probe_line_item (12.50,3)` |
| 94 | type_support_SUITE (group numeric_containers) | `composite_encode_text` | new test | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes pg_temp.probe_line_item (12.50,3)` |
| 95 | type_support_SUITE (group numeric_containers) | `anonymous_record_text` | different by design | different by design: an anonymous record has no catalog fields; codec.custom reads its text form. Test: codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads ROW(1.5::numeric, 'a')` |
| 96 | type_support_SUITE (group numeric_containers) | `nested_composite_text` | new test | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes pg_temp.probe_order ("(0.10,1)",gift)`; `reads pg_temp.probe_order ("(0.10,1)",gift)` |
| 97 | type_support_SUITE (group numeric_containers) | `array_of_ranges_text` | new test | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes numrange[] {"[1.5,2)",empty}`; `reads numrange[] {"[1.5,2)",empty}` |
| 98 | type_support_SUITE (group numeric_containers) | `array_of_composites_text` | new test | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes pg_temp.probe_line_item[] {"(1.5,2)","(-0.25,0)"}`; `reads pg_temp.probe_line_item[] {"(1.5,2)","(-0.25,0)"}` |
| 99 | type_support_SUITE (group numeric_containers) | `numeric_array_encode_text` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes numeric[] {1.50,NULL,NaN}` |
| 100 | type_support_SUITE (group numeric_containers) | `non_decimal_encode_text` | covered | numeric_codec_test.gleam: `writing › writes "0x1F"`; `writing › writes "0o17"`; `writing › writes "0b101 "` |
| 101 | type_support_SUITE (group numeric_containers) | `exponent_with_plus_sign` | covered | numeric_codec_test.gleam: `writing › writes "1.5E+3"` |
| 102 | type_support_SUITE (group numeric_containers) | `range_domain_text` | new test | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes pg_temp.probe_span [1.5,2.5)`; `reads pg_temp.probe_span [1.5,2.5)` |
| 103 | type_support_SUITE (group reload) | `unknown_oid_parameter` | different by design | different by design: a value goes only to a type that its codec takes; for a type with no built-in codec, codec.custom writes the text form. Test: codec_parity_test.gleam: `types with no built-in codec › text does not take pg_node_tree`; `types with no built-in codec › a custom codec takes pg_node_tree` |
| 104 | type_support_SUITE (group reload) | `unknown_oid_in_anonymous_record` | different by design | different by design: an anonymous record is read by codec.custom as its text form, so a field of a type with no codec is part of that text. Test: codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads ROW(1, 'dream=r/dream'::aclitem)` |
| 105 | type_support_SUITE (group codec_errors) | `codec_error_texts` | covered | codec_test.gleam: `int refuses …, an array refuses …, an enum refuses … (one test for each encode error text)` |
| 106 | type_support_SUITE (group codec_errors) | `hstore_keys` | different by design | different by design: hstore keys and values are Gleam Strings; there are no atoms or charlists to accept. Test: codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes hstore "a"=>"1", "b"=>NULL` |
| 107 | type_support_SUITE (group non_finite) | `point_nan` | covered | geometry_range_codecs_test.gleam: `geometric types › gives OutOfRange for a NaN coordinate` |
| 108 | type_support_SUITE (group non_finite) | `point_infinity` | new test | codec_parity_test.gleam: `geometric values that are not finite › gives OutOfRange for a point at Infinity`; `geometric values that are not finite › gives OutOfRange for a point at -Infinity` |
| 109 | type_support_SUITE (group non_finite) | `line_nan` | new test | codec_parity_test.gleam: `geometric values that are not finite › gives OutOfRange for a line with a NaN part` |
| 110 | type_support_SUITE (group non_finite) | `lseg_nan` | new test | codec_parity_test.gleam: `geometric values that are not finite › gives OutOfRange for a line segment with a NaN coordinate` |
| 111 | type_support_SUITE (group non_finite) | `box_nan` | new test | codec_parity_test.gleam: `geometric values that are not finite › gives OutOfRange for a box with a NaN coordinate` |
| 112 | type_support_SUITE (group non_finite) | `path_nan` | new test | codec_parity_test.gleam: `geometric values that are not finite › gives OutOfRange for a path with a NaN coordinate` |
| 113 | type_support_SUITE (group non_finite) | `polygon_infinity` | new test | codec_parity_test.gleam: `geometric values that are not finite › gives OutOfRange for a polygon with a vertex at Infinity` |
| 114 | type_support_SUITE (group non_finite) | `circle_infinity` | new test | codec_parity_test.gleam: `geometric values that are not finite › gives OutOfRange for a circle of radius Infinity` |
| 115 | type_support_SUITE (group non_finite) | `array_of_points_nan` | new test | codec_parity_test.gleam: `geometric values that are not finite › gives OutOfRange for a point array with a NaN coordinate` |
| 116 | type_support_SUITE (group non_finite) | `column_name_as_atom` | covered | row_reader_test.gleam: `the read › gives DecodeFailed for bytes the codec cannot read` |
| 117 | type_support_SUITE (group non_finite) | `finite_values_unchanged` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads point (1.5,-2)`; `reads line {1,-1,0}`; `reads lseg [(0,0),(1,1)]`; `reads box (2,3),(0,1)`; `reads path [(0,0),(1,1),(2,0)]`; `reads polygon ((0,0),(1,1),(1,0))`; `reads circle <(0.5,0),1.5>` |
| 118 | type_support_SUITE (group versions) | `random_vector` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes vector [1,2.5,-3]`; `reads vector [1,2.5,-3]` / fixed values on each version |
| 119 | type_support_SUITE (group versions) | `random_halfvec` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes halfvec [1,2.5,-3]`; `reads halfvec [65504]` / fixed values on each version |
| 120 | type_support_SUITE (group versions) | `random_sparsevec` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes sparsevec {1:1.5,3:-2}/5`; `reads sparsevec {}/3` / fixed values on each version |
| 121 | type_support_SUITE (group versions) | `random_ltree` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes ltree top.science.astronomy`; `reads ltree top.science.astronomy` / fixed values on each version |
| 122 | type_support_SUITE (group versions) | `random_lquery` | new test | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes lquery top.*`; `reads lquery top.*` |
| 123 | type_support_SUITE (group versions) | `random_ltxtquery` | new test | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes ltxtquery top & sci`; `reads ltxtquery top & sci` |
| 124 | type_support_SUITE (group versions) | `random_numrange` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes numrange [1.5,2.50]`; `reads numrange [1.5,2.50]` / fixed values on each version |
| 125 | type_support_SUITE (group versions) | `random_nummultirange` | new test | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes nummultirange {[1.5,2),[3,4)}`; `reads nummultirange {[1.5,2),[3,4)}` |
| 126 | type_support_SUITE (group versions) | `random_composite` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes pg_temp.probe_address ("Main St",12,)`; `writes pg_temp.probe_address ("a""b,c",-1,"")` / fixed values on each version |
| 127 | type_support_SUITE (group versions) | `random_numrange_array` | new test | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes numrange[] {"[1.5,2)",empty}`; `reads numrange[] {"[1.5,2)",empty}` |
| 128 | type_support_SUITE (group versions) | `random_anonymous_record` | different by design | different by design: an anonymous record has no catalog fields; codec.custom reads its text form. Test: codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads ROW(1.5::numeric, 'a')` |
| 129 | type_support_SUITE (group versions) | `random_numeric_array_encode` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes numeric[] {1.50,NULL,NaN}` / fixed values on each version |
| 130 | type_support_SUITE (group versions) | `random_non_decimal_encode` | covered | numeric_codec_test.gleam: `writing › writes "0x1F"`; `writing › writes "-0X_f_F"`; `writing › writes "0xFFFFFFFFFFFFFFFFFFFF"` |
| 131 | type_support_SUITE (group versions) | `random_hstore` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes hstore "a"=>"1", "b"=>NULL`; `writes hstore "x\"y"=>"back\\slash"`; `writes hstore ` / fixed values on each version |
| 132 | type_support_SUITE (group versions) | `random_domain_over_composite` | new test | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes pg_temp.probe_home ("Main St",12,)`; `reads pg_temp.probe_home ("Main St",12,)` |
| 133 | type_support_SUITE (group versions) | `domains_over_enum_and_range` | new test | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes pg_temp.probe_feeling happy`; `reads pg_temp.probe_feeling happy`; `writes pg_temp.probe_span [1.5,2.5)` |
| 134 | types_SUITE (group types) | `oid` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes oid 0`; `writes oid 4294967295` / codec_test.gleam: `int › reads oid as unsigned` |
| 135 | types_SUITE (group types) | `reg_types` | different by design | different by design: the reg types have no built-in codec; codec.custom reads and writes their text form. Test: codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes regclass pg_class`; `writes regtype integer`; `writes regproc now`; `writes regnamespace pg_catalog`; `writes regrole dream`; `writes regconfig simple` |
| 136 | types_SUITE (group types) | `xid_cid` | different by design | different by design: xid and cid have no built-in codec; codec.custom reads and writes their text form. Test: codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes xid 42`; `reads xid 42`; `writes cid 7`; `reads cid 7` |
| 137 | types_SUITE (group types) | `timetz` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes timetz 13:45:30+02`; `reads timetz 01:02:03.000004-05:30` |
| 138 | types_SUITE (group types) | `timetz_array` | new test | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes timetz[] {13:45:30+02}`; `reads timetz[] {13:45:30+02}` |
| 139 | types_SUITE (group types) | `money` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes money $12.50`; `reads money $12.50` |
| 140 | types_SUITE (group types) | `macaddr8` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes macaddr8 08:00:2b:01:02:03:04:05`; `reads macaddr8 08:00:2b:01:02:03:04:05` |
| 141 | types_SUITE (group types) | `box` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes box (2,3),(0,1)`; `reads box (2,3),(0,1)` |
| 142 | types_SUITE (group types) | `xml` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes xml <a>b</a>`; `reads xml <a>b</a>` |
| 143 | types_SUITE (group types) | `cstring` | different by design | different by design: cstring has no built-in codec; codec.custom reads and writes its text form. Test: codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes cstring abc`; `reads cstring abc` |
| 144 | types_SUITE (group types) | `jsonpath` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes jsonpath $."a"`; `reads jsonpath $."a"` |
| 145 | types_SUITE (group types) | `pg_lsn` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes pg_lsn 16/B374D848`; `reads pg_lsn 16/B374D848` |
| 146 | types_SUITE (group types) | `xid8` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes xid8 42`; `reads xid8 42` |
| 147 | types_SUITE (group types) | `pg_snapshot` | different by design | different by design: pg_snapshot has no built-in codec; codec.custom reads and writes its text form. Test: codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes pg_snapshot 10:20:10,14,15`; `reads pg_snapshot 10:20:10,14,15` |
| 148 | types_SUITE (group types) | `txid_snapshot` | different by design | different by design: txid_snapshot has no built-in codec; codec.custom reads and writes its text form. Test: codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes txid_snapshot 10:20:10,14,15`; `reads txid_snapshot 10:20:10,14,15` |
| 149 | types_SUITE (group types) | `void` | different by design | different by design: void has no built-in codec; codec.custom reads and writes its text form. Test: codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes void `; `reads void ` |
| 150 | types_SUITE (group types) | `int2vector` | new test | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads '1 2'::int2vector` / codec.array(codec.int) reads it, as the catalog gives int2vector as an array of int2 |
| 151 | types_SUITE (group types) | `oidvector` | new test | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads '1 2'::oidvector` / codec.array(codec.int) reads it, as an array of oid |
| 152 | types_SUITE (group types) | `tsquery` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes tsquery 'fat' & ( 'rat' \| 'cat' )`; `reads tsquery 'a' <3> 'b'` |
| 153 | types_SUITE (group types) | `multirange` | covered | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes int4multirange {[1,3),[5,7)}`; `reads int4multirange {[1,7)}`; `writes datemultirange {[2024-01-01,2024-01-05)}` |
| 154 | types_SUITE (group types) | `nummultirange` | new test | codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes nummultirange {[1.5,2),[3,4)}`; `reads nummultirange {[1.5,2),[3,4)}` |
| 155 | types_SUITE (group types) | `multirange_base_oid` | covered | geometry_range_codecs_test.gleam: `binary multiranges › takes int4multirange`; `binary multiranges › refuses a multirange whose range type is not a range` |
| 156 | types_SUITE (group types) | `anyarray` | different by design | different by design: anyarray is a pseudo-type with no fixed element type, so codec.array cannot check it before the run; codec.custom reads its text form. Test: codec_probe_test.gleam (each of PostgreSQL 16 to 19): `reads histogram_bounds FROM pg_stats WHERE tablename = 'probe_counts'` / codec_parity_test.gleam: `types with no built-in codec › an array does not take anyarray` |
| 157 | types_SUITE (group types) | `anyarray_parameter` | different by design | different by design: the server never gives a parameter the type anyarray; codec.array writes to the concrete array type of the parameter. Test: codec_parity_test.gleam: `types with no built-in codec › an array does not take anyarray` / codec_probe_test.gleam (each of PostgreSQL 16 to 19): `writes int4[] {1,NULL,3}` |
