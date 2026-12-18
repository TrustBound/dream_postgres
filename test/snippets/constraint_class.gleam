import dream_postgres/sql_state.{
  type SqlState, IntegrityConstraintViolationClass, get_sql_state_class,
}

/// True when the SQLSTATE says that a constraint refused the change.
pub fn is_constraint_failure(sql_state: SqlState) -> Bool {
  get_sql_state_class(sql_state) == IntegrityConstraintViolationClass
}
