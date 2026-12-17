import dream_postgres/table.{type Table, get_table_name}

/// The name of the audit table of a table.
pub fn format_audit_table(table: Table) -> String {
  "audit_" <> get_table_name(table)
}
