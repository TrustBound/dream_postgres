//// The Gleam values of PostgreSQL's geometric types. Every coordinate is a
//// finite `Float`: a `NaN` or an infinite coordinate, which PostgreSQL can
//// store, gives `OutOfRange` when it is read.

import dream_postgres/internal/text_form/float_text.{format_float8_text}
import gleam/list.{map}
import gleam/string.{join}

/// A `point`.
pub type Point {
  /// Locates a position by its x and y coordinates.
  Point(x: Float, y: Float)
}

/// A `line`: the points where `a * x + b * y + c = 0`.
pub type Line {
  /// Describes the line where a times x plus b times y plus c equals zero.
  Line(a: Float, b: Float, c: Float)
}

/// An `lseg`: the segment from `start` to `end`.
pub type LineSegment {
  /// Connects two endpoints without extending past them.
  LineSegment(start: Point, end: Point)
}

/// A `box`, by two opposite corners. PostgreSQL keeps the upper right
/// corner first.
pub type Box {
  /// Bounds a rectangle by its upper right and lower left corners.
  Box(upper_right: Point, lower_left: Point)
}

/// A `path`: open or closed, through its points in order.
pub type Path {
  /// Lists points in traversal order and records whether the ends are joined.
  Path(open: Bool, points: List(Point))
}

/// A `polygon`, by its vertices in order.
pub type Polygon {
  /// Lists the vertices of a closed polygon in order.
  Polygon(vertices: List(Point))
}

/// A `circle`: its center and radius.
pub type Circle {
  /// Describes a circle by its centre and radius.
  Circle(center: Point, radius: Float)
}

/// The text of a point, as PostgreSQL writes it: `(1.5,2)`. Each
/// coordinate has the fewest digits that read back as the same float.
///
/// ### Format the shapes on a map <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/map_features.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/geometry.{
///   Box, Circle, Line, LineSegment, Path, Point, Polygon, box_to_string,
///   circle_to_string, line_segment_to_string, line_to_string, path_to_string,
///   point_to_string, polygon_to_string,
/// }
///
/// /// Format the shapes on a map.
/// pub fn format_map_features() -> List(String) {
///   let origin = Point(0.0, 0.0)
///   let corner = Point(1.0, 1.0)
///   [
///     point_to_string(origin),
///     line_to_string(Line(1.0, -1.0, 0.0)),
///     line_segment_to_string(LineSegment(origin, corner)),
///     box_to_string(Box(corner, origin)),
///     path_to_string(Path(True, [origin, corner])),
///     polygon_to_string(Polygon([origin, corner, Point(1.0, 0.0)])),
///     circle_to_string(Circle(origin, 2.0)),
///   ]
/// }
/// ```
pub fn point_to_string(point: Point) -> String {
  "("
  <> format_float8_text(point.x)
  <> ","
  <> format_float8_text(point.y)
  <> ")"
}

/// The text of a line, as PostgreSQL writes it: `{1,-1,0.5}`.
///
/// ### Format the shapes on a map <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/map_features.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/geometry.{
///   Box, Circle, Line, LineSegment, Path, Point, Polygon, box_to_string,
///   circle_to_string, line_segment_to_string, line_to_string, path_to_string,
///   point_to_string, polygon_to_string,
/// }
///
/// /// Format the shapes on a map.
/// pub fn format_map_features() -> List(String) {
///   let origin = Point(0.0, 0.0)
///   let corner = Point(1.0, 1.0)
///   [
///     point_to_string(origin),
///     line_to_string(Line(1.0, -1.0, 0.0)),
///     line_segment_to_string(LineSegment(origin, corner)),
///     box_to_string(Box(corner, origin)),
///     path_to_string(Path(True, [origin, corner])),
///     polygon_to_string(Polygon([origin, corner, Point(1.0, 0.0)])),
///     circle_to_string(Circle(origin, 2.0)),
///   ]
/// }
/// ```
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
///
/// ### Format the shapes on a map <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/map_features.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/geometry.{
///   Box, Circle, Line, LineSegment, Path, Point, Polygon, box_to_string,
///   circle_to_string, line_segment_to_string, line_to_string, path_to_string,
///   point_to_string, polygon_to_string,
/// }
///
/// /// Format the shapes on a map.
/// pub fn format_map_features() -> List(String) {
///   let origin = Point(0.0, 0.0)
///   let corner = Point(1.0, 1.0)
///   [
///     point_to_string(origin),
///     line_to_string(Line(1.0, -1.0, 0.0)),
///     line_segment_to_string(LineSegment(origin, corner)),
///     box_to_string(Box(corner, origin)),
///     path_to_string(Path(True, [origin, corner])),
///     polygon_to_string(Polygon([origin, corner, Point(1.0, 0.0)])),
///     circle_to_string(Circle(origin, 2.0)),
///   ]
/// }
/// ```
pub fn line_segment_to_string(segment: LineSegment) -> String {
  "[" <> format_points([segment.start, segment.end]) <> "]"
}

/// The text of a box, as PostgreSQL writes it, upper right corner first:
/// `(2,3),(0,1)`.
///
/// ### Format the shapes on a map <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/map_features.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/geometry.{
///   Box, Circle, Line, LineSegment, Path, Point, Polygon, box_to_string,
///   circle_to_string, line_segment_to_string, line_to_string, path_to_string,
///   point_to_string, polygon_to_string,
/// }
///
/// /// Format the shapes on a map.
/// pub fn format_map_features() -> List(String) {
///   let origin = Point(0.0, 0.0)
///   let corner = Point(1.0, 1.0)
///   [
///     point_to_string(origin),
///     line_to_string(Line(1.0, -1.0, 0.0)),
///     line_segment_to_string(LineSegment(origin, corner)),
///     box_to_string(Box(corner, origin)),
///     path_to_string(Path(True, [origin, corner])),
///     polygon_to_string(Polygon([origin, corner, Point(1.0, 0.0)])),
///     circle_to_string(Circle(origin, 2.0)),
///   ]
/// }
/// ```
pub fn box_to_string(box: Box) -> String {
  format_points([box.upper_right, box.lower_left])
}

/// The text of a path, as PostgreSQL writes it: `[(0,0),(1,1)]` when it is
/// open and `((0,0),(1,1),(1,0))` when it is closed.
///
/// ### Format the shapes on a map <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/map_features.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/geometry.{
///   Box, Circle, Line, LineSegment, Path, Point, Polygon, box_to_string,
///   circle_to_string, line_segment_to_string, line_to_string, path_to_string,
///   point_to_string, polygon_to_string,
/// }
///
/// /// Format the shapes on a map.
/// pub fn format_map_features() -> List(String) {
///   let origin = Point(0.0, 0.0)
///   let corner = Point(1.0, 1.0)
///   [
///     point_to_string(origin),
///     line_to_string(Line(1.0, -1.0, 0.0)),
///     line_segment_to_string(LineSegment(origin, corner)),
///     box_to_string(Box(corner, origin)),
///     path_to_string(Path(True, [origin, corner])),
///     polygon_to_string(Polygon([origin, corner, Point(1.0, 0.0)])),
///     circle_to_string(Circle(origin, 2.0)),
///   ]
/// }
/// ```
pub fn path_to_string(path: Path) -> String {
  case path.open {
    True -> "[" <> format_points(path.points) <> "]"
    False -> "(" <> format_points(path.points) <> ")"
  }
}

/// The text of a polygon, as PostgreSQL writes it: `((0,0),(1,1),(1,0))`.
///
/// ### Format the shapes on a map <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/map_features.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/geometry.{
///   Box, Circle, Line, LineSegment, Path, Point, Polygon, box_to_string,
///   circle_to_string, line_segment_to_string, line_to_string, path_to_string,
///   point_to_string, polygon_to_string,
/// }
///
/// /// Format the shapes on a map.
/// pub fn format_map_features() -> List(String) {
///   let origin = Point(0.0, 0.0)
///   let corner = Point(1.0, 1.0)
///   [
///     point_to_string(origin),
///     line_to_string(Line(1.0, -1.0, 0.0)),
///     line_segment_to_string(LineSegment(origin, corner)),
///     box_to_string(Box(corner, origin)),
///     path_to_string(Path(True, [origin, corner])),
///     polygon_to_string(Polygon([origin, corner, Point(1.0, 0.0)])),
///     circle_to_string(Circle(origin, 2.0)),
///   ]
/// }
/// ```
pub fn polygon_to_string(polygon: Polygon) -> String {
  "(" <> format_points(polygon.vertices) <> ")"
}

/// The text of a circle, as PostgreSQL writes it: `<(1,2),3>`.
///
/// ### Format the shapes on a map <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/map_features.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_postgres/geometry.{
///   Box, Circle, Line, LineSegment, Path, Point, Polygon, box_to_string,
///   circle_to_string, line_segment_to_string, line_to_string, path_to_string,
///   point_to_string, polygon_to_string,
/// }
///
/// /// Format the shapes on a map.
/// pub fn format_map_features() -> List(String) {
///   let origin = Point(0.0, 0.0)
///   let corner = Point(1.0, 1.0)
///   [
///     point_to_string(origin),
///     line_to_string(Line(1.0, -1.0, 0.0)),
///     line_segment_to_string(LineSegment(origin, corner)),
///     box_to_string(Box(corner, origin)),
///     path_to_string(Path(True, [origin, corner])),
///     polygon_to_string(Polygon([origin, corner, Point(1.0, 0.0)])),
///     circle_to_string(Circle(origin, 2.0)),
///   ]
/// }
/// ```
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
