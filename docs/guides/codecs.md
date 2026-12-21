# Codecs

A codec connects a Gleam type and a PostgreSQL type. It writes a Gleam value as a parameter, and it reads a column back into a Gleam value. The module `dream_postgres/codec` has the codecs. This guide lists each codec with the PostgreSQL types that it takes, then shows the codecs that you build: nullable values, arrays, enums, JSON, types with no codec, and composite types.

## Table of Contents

- [The checks of a codec](#the-checks-of-a-codec)
- [Every codec](#every-codec)
- [NULL](#null)
- [Arrays](#arrays)
- [Enums](#enums)
- [JSON](#json)
- [A type with no codec](#a-type-with-no-codec)
- [Composite types](#composite-types)
- [Placeholders](#placeholders)

## The checks of a codec

Each codec knows the PostgreSQL types that it takes. Before each run, Dream Postgres checks the codec of each parameter and of each column against the type that the server gave. A codec that does not take the type is a `Failed` error, and the query does not run. So `codec.int` cannot read a `text` column by mistake.

A value that does not fit is refused before the query goes to the server. For example, `codec.int` refuses 40000 for an `int2` parameter.

## Every codec

| Codec | PostgreSQL types | Gleam type |
|---|---|---|
| `codec.int` | `int2`, `int4`, `int8`, `oid` | `Int` |
| `codec.float` | `float4`, `float8` | `Float` |
| `codec.money` | `money` | `Int`, the amount in the smallest unit, such as `1250` for `$12.50` |
| `codec.bool` | `bool` | `Bool` |
| `codec.text` | `text`, `varchar`, `bpchar`, `char`, `name`, and the extension type `citext` | `String` |
| `codec.xml` | `xml` | `String`, the text of the document |
| `codec.bytea` | `bytea` | `BitArray` |
| `codec.uuid` | `uuid` | `dream_uuid.Uuid` |
| `codec.numeric` | `numeric` | `String`, the exact text, such as `"1234.5600"` |
| `codec.json` | `json` | `dream_postgres/json.Json` |
| `codec.jsonb` | `jsonb` | `dream_postgres/json.Json` |
| `codec.json_path` | `jsonpath` | `String`, the text of the path |
| `codec.date` | `date` | `gleam/time/calendar.Date` |
| `codec.date_or_infinite` | `date` | `MaybeInfinite(Date)` |
| `codec.time` | `time` | `gleam/time/calendar.TimeOfDay` |
| `codec.time_with_offset` | `timetz` | `dream_postgres/time.TimeWithOffset` |
| `codec.timestamp` | `timestamp`, read as UTC | `gleam/time/timestamp.Timestamp` |
| `codec.timestamp_or_infinite` | `timestamp` | `MaybeInfinite(Timestamp)` |
| `codec.timestamp_with_time_zone` | `timestamptz` | `Timestamp` |
| `codec.timestamp_with_time_zone_or_infinite` | `timestamptz` | `MaybeInfinite(Timestamp)` |
| `codec.interval` | `interval` | `dream_postgres/time.Interval` |
| `codec.interval_or_infinite` | `interval` | `MaybeInfinite(Interval)` |
| `codec.ip_network` | `inet`, `cidr` | `dream_postgres/network.IpNetwork` |
| `codec.mac_address` | `macaddr`, `macaddr8` | `dream_postgres/network.MacAddress` |
| `codec.bit_string` | `bit`, `varbit` | `BitArray` of exactly their bits |
| `codec.tid` | `tid` | `dream_postgres/tid.Tid` |
| `codec.log_sequence_number` | `pg_lsn` | `Int` |
| `codec.transaction_id` | `xid8` | `Int` |
| `codec.hstore()` | the extension type `hstore` | `Dict(String, Option(String))` |
| `codec.label_path` | the ltree type `ltree` | `String`, such as `"top.science.physics"` |
| `codec.label_path_query` | the ltree type `lquery` | `String` |
| `codec.label_path_text_query` | the ltree type `ltxtquery` | `String` |
| `codec.point` | `point` | `dream_postgres/geometry.Point` |
| `codec.line` | `line` | `Line` |
| `codec.line_segment` | `lseg` | `LineSegment` |
| `codec.box` | `box` | `Box` |
| `codec.path` | `path` | `Path` |
| `codec.polygon` | `polygon` | `Polygon` |
| `codec.circle` | `circle` | `Circle` |
| `codec.range(element)` | a range type of the element, such as `int4range`, `daterange` or `tstzrange` | `dream_postgres/range.Range(a)` |
| `codec.multirange(element)` | a multirange type of the element | `List(Range(a))` |
| `codec.text_search_vector` | `tsvector` | `dream_postgres/text_search.TsVector` |
| `codec.text_search_query` | `tsquery` | `TsQuery` |
| `codec.vector` | the pgvector type `vector` | `dream_postgres/vector.Vector` |
| `codec.half_vector` | the pgvector type `halfvec` | `HalfVector` |
| `codec.sparse_vector` | the pgvector type `sparsevec` | `SparseVector` |
| `codec.nullable(inner)` | the types of `inner`, and NULL | `Option(a)` |
| `codec.array(element)` | a one-dimensional array of the element type | `List(a)` |
| `codec.enum(..)` | one enum type | your own type |
| `codec.custom(..)` | one type, in its text form | your own type |
| `row.composite(..)` | one composite type | your own type |

Some values need care:

- `codec.float` gives `OutOfRange` for `NaN` and the infinities, because a `Float` cannot hold them.
- `codec.numeric` keeps every digit. No float rounding happens. It also reads `"NaN"` and `"Infinity"`.
- `codec.date`, `codec.timestamp` and `codec.timestamp_with_time_zone` give `OutOfRange` for `infinity` and `-infinity`. The `_or_infinite` codecs read them as `PositiveInfinity` and `NegativeInfinity`.
- `codec.timestamp` rounds a value to the nearest microsecond, as PostgreSQL stores it.
- `codec.interval_or_infinite` reads the infinite intervals of PostgreSQL 17 and later. PostgreSQL 16 has no infinite interval, and it reads a `PositiveInfinity` parameter as the largest finite interval.
- `codec.money` gives the raw amount. The setting `lc_monetary` of the server gives the number of fraction digits.
- `codec.xml` sends the text as UTF-8, so an encoding declaration in the text must name UTF-8 or be left out.
- `codec.ip_network` refuses a `cidr` parameter with bits set right of its prefix, before the query goes to the server.

## NULL

A codec reads a NULL column as an error: `UnexpectedNull`, which names the column. `codec.nullable(inner)` takes NULL too, as `None`, and writes `None` as NULL. This query reads the balance of each user, and a user with no account has no balance:

### Read a column that can be NULL <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/balances.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_errors.{type Error}
import dream_postgres/codec.{int, nullable, text}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection}
import dream_postgres/query.{all, query}
import dream_postgres/row.{column, row}
import gleam/option.{type Option}

/// Gives the email of each user and the balance of the user's account. A
/// user with no account has no balance: the column is NULL, read as None.
pub fn balances(
  connection: Connection,
) -> Result(List(#(String, Option(Int))), Error(PostgresError)) {
  let email_and_balance = {
    use email <- column(text)
    use balance <- column(nullable(int))
    row(#(email, balance))
  }
  "SELECT users.email, accounts.balance FROM users
  LEFT JOIN accounts ON accounts.user_id = users.id ORDER BY users.id"
  |> query
  |> all(email_and_balance, connection)
}
```

## Arrays

`codec.array(element)` reads and writes a one-dimensional array as a `List`. An array whose elements can be NULL needs a nullable element codec, `codec.array(codec.nullable(codec.int))`:

### An array parameter <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/find_users.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_errors.{type Error}
import dream_postgres/codec.{array, int}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection}
import dream_postgres/query.{all, parameter, query}
import snippets/user_row.{type User, user_row}

/// Gives the users with the ids. The list goes to PostgreSQL as one array
/// parameter.
pub fn find_users(
  user_ids: List(Int),
  connection: Connection,
) -> Result(List(User), Error(PostgresError)) {
  "SELECT id, email, name FROM users WHERE id = ANY($1) ORDER BY id"
  |> query
  |> parameter(array(int), user_ids)
  |> all(user_row(), connection)
}
```

## Enums

`codec.enum(type_name, first, rest)` takes the name of the enum type and each value with its label. The labels must be every label of the type in the database, or the check before the run refuses the query:

### An enum codec <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/mood_codec.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_postgres/codec.{type Codec, enum}

/// The values of the PostgreSQL enum
/// `CREATE TYPE mood AS ENUM ('happy', 'sad')`.
pub type Mood {
  Happy
  Sad
}

/// Every label of the enum, each with its value.
pub fn mood_codec() -> Codec(Mood) {
  enum("mood", #(Happy, "happy"), [#(Sad, "sad")])
}
```

## JSON

`codec.json` and `codec.jsonb` read and write a `Json` value of `dream_postgres/json`. That value is always a valid JSON document. `json.gleam_json_to_json` makes one from a `gleam_json` value, and `json.deserialize_json` reads it with a decoder:

### Write and read a JSON document <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/theme_json.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_postgres/json.{type Json, deserialize_json, gleam_json_to_json}
import gleam/dynamic/decode.{type Decoder, field, success}
import gleam/json.{type DecodeError, object} as gleam_json

pub type Theme {
  Theme(dark: Bool, font_size: Int)
}

/// The theme as a JSON document, for a `json` or a `jsonb` parameter.
pub fn theme_document(theme: Theme) -> Json {
  object([
    #("dark", gleam_json.bool(theme.dark)),
    #("font_size", gleam_json.int(theme.font_size)),
  ])
  |> gleam_json_to_json
}

/// The theme of a JSON document that a `json` or a `jsonb` column gave.
pub fn theme_from_document(document: Json) -> Result(Theme, DecodeError) {
  deserialize_json(document, theme_decoder())
}

fn theme_decoder() -> Decoder(Theme) {
  use dark <- field("dark", decode.bool)
  use font_size <- field("font_size", decode.int)
  success(Theme(dark:, font_size:))
}
```

`json.parse_json` makes a value from a text, and gives an error for a text that is not valid JSON. `json.json_to_string` gives the text.

## A type with no codec

`codec.custom` makes a codec for a type that Dream Postgres has no codec for, such as the type of an extension. It also gives a type a Gleam type of your own. It reads and writes the text form of the type. The `from_text` function gives an error for a text that it cannot read. This example reads an `ltree` path as its labels, where `codec.label_path` gives the text:

### A codec for ltree <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/category_path_codec.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_postgres/codec.{type Codec, custom}
import gleam/string.{join, split}

/// A path of the extension type `ltree`, such as `shop.books.poetry`.
pub type CategoryPath {
  CategoryPath(labels: List(String))
}

/// Writes and reads an `ltree` value as its text.
pub fn category_path_codec() -> Codec(CategoryPath) {
  custom(
    type_name: "ltree",
    to_text: category_path_to_text,
    from_text: category_path_from_text,
    placeholder: CategoryPath(labels: []),
  )
}

fn category_path_to_text(path: CategoryPath) -> String {
  join(path.labels, with: ".")
}

fn category_path_from_text(text: String) -> Result(CategoryPath, String) {
  Ok(CategoryPath(labels: split(text, on: ".")))
}
```

A custom codec uses the text format, so a composite type cannot hold it.

## Composite types

`row.composite` makes a codec of a composite type. It reads a value with a row reader, the same as a row of a query. It writes a value as a list of `codec.field` values, in the order of the fields of the type:

### A composite codec <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/address_codec.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_postgres/codec.{type Codec, type Field, field, nullable, text}
import dream_postgres/row.{column, composite, row}
import gleam/option.{type Option, None}

/// The values of the PostgreSQL composite type
/// `CREATE TYPE address AS (street text, city text)`.
pub type Address {
  Address(street: String, city: Option(String))
}

/// Reads an address with a row reader, and writes it as its fields in the
/// order of the type.
pub fn address_codec() -> Codec(Address) {
  composite(
    "address",
    read: {
      use street <- column(text)
      use city <- column(nullable(text))
      row(Address(street:, city:))
    },
    write: address_fields,
    placeholder: Address(street: "", city: None),
  )
}

fn address_fields(address: Address) -> List(Field) {
  [field(text, address.street), field(nullable(text), address.city)]
}
```

## Placeholders

Each codec has a placeholder: a value of its type for a query that only gets checked and never runs, such as a query of the boot check. `codec.get_codec_placeholder(codec)` gives it. `codec.custom` and `row.composite` take the placeholder as an argument. The placeholder of `codec.enum` is its first value. The [boot check guide](boot-check.md) shows its use.
