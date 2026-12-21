//// Result columns with the description of their type, the way a row
//// reader checks them.

import dream_postgres/raw.{type ColumnDescription, type TypeDescription}
import fixtures/column_description

/// A result column and its public PostgreSQL type metadata.
pub type DescribedColumn {
  /// A column returned by a statement interceptor.
  DescribedColumn(
    column: ColumnDescription(String),
    type_description: TypeDescription,
  )
}

/// The result column `name` of the type `type_description`.
///
/// ## Example
///
/// ```gleam
/// described_column.new("id", type_catalog.int4())
/// ```
pub fn new(name: String, type_description: TypeDescription) -> DescribedColumn {
  DescribedColumn(
    column: column_description.new(name, type_description.id),
    type_description:,
  )
}
