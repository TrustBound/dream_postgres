//// A composite codec for the composite type `label` of the test catalog
//// (`type_catalog.label()`), whose `path` field has a codec in the text
//// format.

import dream_postgres/codec.{type Codec, type Field, custom, field, text}
import dream_postgres/row.{column, composite, row}
import fixtures/ltree_codec.{ltree_codec}
import gleam/function.{identity}

/// A codec for the composite type `label`: a name and an `ltree` path. A
/// composite field needs a codec in the binary format, so the codec does
/// not take the type and cannot write a value.
///
/// ## Example
///
/// ```gleam
/// #("home", "top.home")
/// |> should
/// |> encode_as(label_codec(), type_catalog.label())
/// ```
pub fn label_codec() -> Codec(#(String, String)) {
  composite(
    "label",
    read: {
      use name <- column(text)
      use path <- column(ltree_codec())
      row(#(name, path))
    },
    write: label_fields,
    placeholder: #("", ""),
  )
}

/// The reader accepts both text columns in binary. The writer supplies
/// the second value through a custom codec in PostgreSQL text format.
pub fn create_text_writer() -> Codec(#(String, String)) {
  composite(
    "label",
    read: {
      use name <- column(text)
      use path <- column(text)
      row(#(name, path))
    },
    write: write_text_fields,
    placeholder: #("", ""),
  )
}

fn write_text_fields(label: #(String, String)) -> List(Field) {
  let path =
    custom(type_name: "text", to_text: identity, from_text: Ok, placeholder: "")
  [field(text, label.0), field(path, label.1)]
}

fn label_fields(label: #(String, String)) -> List(Field) {
  [field(text, label.0), field(ltree_codec(), label.1)]
}
