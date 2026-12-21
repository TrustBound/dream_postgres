//// The codecs of the geometric types, in PostgreSQL's binary formats. Each
//// coordinate is a float8:
////
//// - `point`: x, y. `line`: a, b, c. `lseg`: the two points.
//// - `box`: the upper right point, then the lower left point.
//// - `path`: 1 for closed or 0 for open, the number of points (32 bits),
////   then the points. `polygon`: the number of points, then the points.
//// - `circle`: the center, then the radius.

import dream_postgres/geometry.{
  type Box, type Circle, type Line, type LineSegment, type Path, type Point,
  type Polygon, Box, Circle, Line, LineSegment, Path, Point, Polygon,
}
import dream_postgres/internal/codec/value_reading.{
  type DecodeIssue, type TypeLookup, Malformed, is_base, parse_float8,
  serialize_binary_bytes,
}
import dream_postgres/raw.{type Cell, type TypeDescription, Binary}
import gleam/list.{fold, length, reverse}
import gleam/result.{try}

// --- accepts -------------------------------------------------------------------

pub fn is_point_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["point"])
}

pub fn is_line_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["line"])
}

pub fn is_line_segment_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["lseg"])
}

pub fn is_box_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["box"])
}

pub fn is_path_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["path"])
}

pub fn is_polygon_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["polygon"])
}

pub fn is_circle_accepted(
  description: TypeDescription,
  _lookup: TypeLookup,
) -> Bool {
  is_base(description, ["circle"])
}

pub fn serialize_point(
  value: Point,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  Ok(Binary(serialize_point_bytes(value)))
}

pub fn serialize_line(
  value: Line,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  case is_degenerate_line(value) {
    True -> Error("a line with a and b both 0 is not a line")
    False ->
      Ok(
        Binary(<<
          value.a:float-size(64),
          value.b:float-size(64),
          value.c:float-size(64),
        >>),
      )
  }
}

pub fn serialize_line_segment(
  value: LineSegment,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  Ok(
    Binary(<<
      serialize_point_bytes(value.start):bits,
      serialize_point_bytes(value.end):bits,
    >>),
  )
}

pub fn serialize_box(
  value: Box,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  Ok(
    Binary(<<
      serialize_point_bytes(value.upper_right):bits,
      serialize_point_bytes(value.lower_left):bits,
    >>),
  )
}

pub fn serialize_path(
  value: Path,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  let closed = case value.open {
    True -> 0
    False -> 1
  }
  serialize_path_points(value, closed)
}

pub fn serialize_polygon(
  value: Polygon,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  case value.vertices {
    [] -> Error("a polygon needs at least one vertex")
    _ ->
      Ok(
        Binary(<<
          { length(value.vertices) }:size(32),
          serialize_points_bytes(value.vertices):bits,
        >>),
      )
  }
}

pub fn serialize_circle(
  value: Circle,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Cell, String) {
  case value.radius <. 0.0 {
    True -> Error("a circle cannot have a negative radius")
    False ->
      Ok(
        Binary(<<
          serialize_point_bytes(value.center):bits,
          value.radius:float-size(64),
        >>),
      )
  }
}

pub fn deserialize_point(
  value: Cell,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Point, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  use #(found, rest) <- try(parse_point(bytes))
  finish(found, rest)
}

pub fn deserialize_line(
  value: Cell,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Line, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  use #(a, rest) <- try(parse_float8(bytes))
  use #(b, rest) <- try(parse_float8(rest))
  use #(c, rest) <- try(parse_float8(rest))
  finish(Line(a, b, c), rest)
}

pub fn deserialize_line_segment(
  value: Cell,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(LineSegment, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  use #(start, rest) <- try(parse_point(bytes))
  use #(end, rest) <- try(parse_point(rest))
  finish(LineSegment(start, end), rest)
}

pub fn deserialize_box(
  value: Cell,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Box, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  use #(upper_right, rest) <- try(parse_point(bytes))
  use #(lower_left, rest) <- try(parse_point(rest))
  finish(Box(upper_right, lower_left), rest)
}

pub fn deserialize_path(
  value: Cell,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Path, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  case bytes {
    <<closed, count:size(32), rest:bits>> -> {
      use #(points, rest) <- try(parse_points(rest, count, []))
      finish(Path(open: closed == 0, points:), rest)
    }
    _ -> Error(Malformed("the path's header is cut short"))
  }
}

pub fn deserialize_polygon(
  value: Cell,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Polygon, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  case bytes {
    <<count:size(32), rest:bits>> -> {
      use #(vertices, rest) <- try(parse_points(rest, count, []))
      finish(Polygon(vertices), rest)
    }
    _ -> Error(Malformed("the polygon's header is cut short"))
  }
}

pub fn deserialize_circle(
  value: Cell,
  _description: TypeDescription,
  _lookup: TypeLookup,
) -> Result(Circle, DecodeIssue) {
  use bytes <- try(serialize_binary_bytes(value))
  use #(center, rest) <- try(parse_point(bytes))
  use #(radius, rest) <- try(parse_float8(rest))
  finish(Circle(center, radius), rest)
}

// --- encode --------------------------------------------------------------------

fn serialize_point_bytes(value: Point) -> BitArray {
  <<value.x:float-size(64), value.y:float-size(64)>>
}

fn serialize_points_bytes(points: List(Point)) -> BitArray {
  fold(points, <<>>, append_point)
}

// --- decode --------------------------------------------------------------------

fn parse_point(bytes: BitArray) -> Result(#(Point, BitArray), DecodeIssue) {
  use #(x, rest) <- try(parse_float8(bytes))
  use #(y, rest) <- try(parse_float8(rest))
  Ok(#(Point(x, y), rest))
}

fn parse_points(
  bytes: BitArray,
  remaining: Int,
  points: List(Point),
) -> Result(#(List(Point), BitArray), DecodeIssue) {
  case remaining {
    0 -> Ok(#(reverse(points), bytes))
    _ -> {
      use #(found, rest) <- try(parse_point(bytes))
      parse_points(rest, remaining - 1, [found, ..points])
    }
  }
}

fn finish(value: a, rest: BitArray) -> Result(a, DecodeIssue) {
  case rest {
    <<>> -> Ok(value)
    _ -> Error(Malformed("the value has bytes after its end"))
  }
}

fn append_point(bytes, value) {
  <<bytes:bits, serialize_point_bytes(value):bits>>
}

fn is_degenerate_line(value: Line) -> Bool {
  value.a == 0.0 && value.b == 0.0
}

fn serialize_path_points(value: Path, closed: Int) {
  case value.points {
    [] -> Error("a path needs at least one point")
    _ ->
      Ok(
        Binary(<<
          closed,
          { length(value.points) }:size(32),
          serialize_points_bytes(value.points):bits,
        >>),
      )
  }
}
