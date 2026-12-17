import dream_postgres/interceptor.{
  type Outcome, type Request, type RequestKind, CopyFrom, CopyTo, Sql, Statement,
  refuse,
}
import dream_postgres/table.{get_table_name}

pub fn refuse_audit_copies(
  request: Request,
  next: fn(Request) -> Outcome,
) -> Outcome {
  case copies_into_audit_log(request.kind) {
    True -> Error(refuse("audit_log takes no COPY"))
    False -> next(request)
  }
}

fn copies_into_audit_log(kind: RequestKind) -> Bool {
  case kind {
    CopyFrom(table:, ..) -> get_table_name(table) == "audit_log"
    Statement | Sql | CopyTo -> False
  }
}
