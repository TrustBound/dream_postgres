//// A composite codec for the composite type `label` of the test catalog
//// (`type_catalog.label()`), whose `path` field has a codec in the text
//// format.

import dream_postgres/codec.{type Codec, type Field, composite, field, text}
import dream_postgres/row.{column, row}
import fixtures/ltree_codec.{ltree_codec}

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

fn label_fields(label: #(String, String)) -> List(Field) {
  [field(text, label.0), field(ltree_codec(), label.1)]
}
