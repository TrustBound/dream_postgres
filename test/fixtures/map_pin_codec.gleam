//// A custom codec of an app's own point type, as an app writes one for a
//// type that Dream Postgres has no codec for. Its record has the same
//// name and fields as `geometry.Point`.

import dream_postgres/codec.{type Codec}
import gleam/float
import gleam/string

/// A pin on a map, in degrees.
pub type Point {
  Point(x: Float, y: Float)
}

/// A codec of the type `geography`, written as `x y`.
pub fn map_pin_codec() -> Codec(Point) {
  codec.custom(
    type_name: "geography",
    to_text: pin_to_text,
    from_text: pin_from_text,
    placeholder: Point(x: 0.0, y: 0.0),
  )
}

fn pin_to_text(pin: Point) -> String {
  float.to_string(pin.x) <> " " <> float.to_string(pin.y)
}

fn pin_from_text(text: String) -> Result(Point, String) {
  case string.split(text, " ") {
    [x, y] -> pin_from_parts(x, y)
    _ -> Error("not a pin: " <> text)
  }
}

fn pin_from_parts(x: String, y: String) -> Result(Point, String) {
  case float.parse(x), float.parse(y) {
    Ok(parsed_x), Ok(parsed_y) -> Ok(Point(x: parsed_x, y: parsed_y))
    _, _ -> Error("not a pin: " <> x <> " " <> y)
  }
}
