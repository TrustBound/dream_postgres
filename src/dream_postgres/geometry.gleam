//// The Gleam values of PostgreSQL's geometric types. Every coordinate is a
//// finite `Float`: a `NaN` or an infinite coordinate, which PostgreSQL can
//// store, gives `OutOfRange` when it is read.

import dream_postgres/internal/text_form/float_text.{format_float8_text}
import gleam/list.{map}
import gleam/string.{join}

/// A `point`.
pub type Point {
  Point(x: Float, y: Float)
}

/// A `line`: the points where `a * x + b * y + c = 0`.
pub type Line {
  Line(a: Float, b: Float, c: Float)
}

/// An `lseg`: the segment from `start` to `end`.
pub type LineSegment {
  LineSegment(start: Point, end: Point)
}

/// A `box`, by two opposite corners. PostgreSQL keeps the upper right
/// corner first.
pub type Box {
  Box(upper_right: Point, lower_left: Point)
}

/// A `path`: open or closed, through its points in order.
pub type Path {
  Path(open: Bool, points: List(Point))
}

/// A `polygon`, by its vertices in order.
pub type Polygon {
  Polygon(vertices: List(Point))
}

/// A `circle`: its center and radius.
pub type Circle {
  Circle(center: Point, radius: Float)
}

/// The text of a point, as PostgreSQL writes it: `(1.5,2)`. Each
/// coordinate has the fewest digits that read back as the same float.
pub fn point_to_string(point: Point) -> String {
  "("
  <> format_float8_text(point.x)
  <> ","
  <> format_float8_text(point.y)
  <> ")"
}

/// The text of a line, as PostgreSQL writes it: `{1,-1,0.5}`.
pub fn line_to_string(line: Line) -> String {
  "{"
  <> format_float8_text(line.a)
  <> ","
  <> format_float8_text(line.b)
  <> ","
  <> format_float8_text(line.c)
  <> "}"
}

/// The text of a line segment, as PostgreSQL writes it: `[(0,0),(1,1)]`.
pub fn line_segment_to_string(segment: LineSegment) -> String {
  "[" <> format_points([segment.start, segment.end]) <> "]"
}

/// The text of a box, as PostgreSQL writes it, upper right corner first:
/// `(2,3),(0,1)`.
pub fn box_to_string(box: Box) -> String {
  format_points([box.upper_right, box.lower_left])
}

/// The text of a path, as PostgreSQL writes it: `[(0,0),(1,1)]` when it is
/// open and `((0,0),(1,1),(1,0))` when it is closed.
pub fn path_to_string(path: Path) -> String {
  case path.open {
    True -> "[" <> format_points(path.points) <> "]"
    False -> "(" <> format_points(path.points) <> ")"
  }
}

/// The text of a polygon, as PostgreSQL writes it: `((0,0),(1,1),(1,0))`.
pub fn polygon_to_string(polygon: Polygon) -> String {
  "(" <> format_points(polygon.vertices) <> ")"
}

/// The text of a circle, as PostgreSQL writes it: `<(1,2),3>`.
pub fn circle_to_string(circle: Circle) -> String {
  "<"
  <> point_to_string(circle.center)
  <> ","
  <> format_float8_text(circle.radius)
  <> ">"
}

fn format_points(points: List(Point)) -> String {
  points
  |> map(point_to_string)
  |> join(",")
}
