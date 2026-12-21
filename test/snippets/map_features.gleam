import dream_postgres/geometry.{
  Box, Circle, Line, LineSegment, Path, Point, Polygon, box_to_string,
  circle_to_string, line_segment_to_string, line_to_string, path_to_string,
  point_to_string, polygon_to_string,
}

/// Format the shapes on a map.
pub fn format_map_features() -> List(String) {
  let origin = Point(0.0, 0.0)
  let corner = Point(1.0, 1.0)
  [
    point_to_string(origin),
    line_to_string(Line(1.0, -1.0, 0.0)),
    line_segment_to_string(LineSegment(origin, corner)),
    box_to_string(Box(corner, origin)),
    path_to_string(Path(True, [origin, corner])),
    polygon_to_string(Polygon([origin, corner, Point(1.0, 0.0)])),
    circle_to_string(Circle(origin, 2.0)),
  ]
}
