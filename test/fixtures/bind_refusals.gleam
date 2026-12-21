//// Check parameter counts locally, then use the disposable server
//// to verify SQLSTATE and recovery when a peer changes one Bind.

import dream_errors.{get_cause}
import dream_postgres/codec.{int, uuid}
import dream_postgres/config.{set_pool_size}
import dream_postgres/pool.{run_with_connection, start_pool, stop_pool}
import dream_postgres/query.{affected, parameter, query}
import dream_uuid.{nil}
import driver/proxy.{type Proxy, start_proxy, stop_proxy}
import fixtures/parity_session.{
  type Session, read_rows, read_server_code, read_tag, run_session,
}
import fixtures/server_pools.{config}
import gleam/list.{fold}
import gleam/result.{flatten, map_error, try}
import gleam/string.{inspect}

/// Change only the parameter fields of the next Bind.
pub type Fault {
  /// One parameter expected, none sent.
  Missing
  /// A single input becomes two text values.
  Extra
  /// Send five bytes for a binary UUID.
  ShortUuid
}

const select_integer = "SELECT $1::int4"

/// Observe the client's own arity error before the request goes on the wire.
pub fn read_mismatch(session: Session, values) {
  use held <- run_session(session)
  let statement =
    fold(values, query(select_integer), fn(statement, value) {
      parameter(statement, int, value)
    })
  case affected(statement, held) {
    Error(error) -> Ok(get_cause(error).reason)
    Ok(count) -> Error("Expected parameter validation, got " <> inspect(count))
  }
}

/// Report the actual PostgreSQL refusal.
pub fn read_rejection(port, fault) {
  use code, _held <- after_refusal(port, fault)
  Ok(code)
}

/// Read a NULL on the same checkout after a refused Bind.
pub fn read_recovery(port) {
  use _code, held <- after_refusal(port, Missing)
  read_rows("SELECT NULL", held)
}

/// Run a DDL statement on the same checkout after a short binary value.
pub fn read_after_uuid(port) {
  use _code, held <- after_refusal(port, ShortUuid)
  read_tag("CREATE TEMP TABLE parity_after_refusal (id integer)", held)
}

@external(erlang, "driver_proxy_ffi", "replace_bind")
fn replace_bind(proxy: Proxy, fields: BitArray) -> Nil

fn after_refusal(port, fault, run) {
  use #(local, proxy) <- try(start_proxy(port))
  let result = with_pool(local, proxy, fault, run)
  stop_proxy(proxy)
  result
}

fn with_pool(port, proxy, fault, run) {
  use pool <- try(
    config(port) |> set_pool_size(1) |> start_pool |> map_error(inspect),
  )
  let result = run_with_connection(pool, run: provoke(proxy, fault, run, _))
  stop_pool(pool)
  result |> map_error(inspect) |> flatten
}

fn provoke(proxy, fault, run, held) {
  let statement = create_statement(fault)
  use _count <- try(affected(statement, held) |> map_error(inspect))
  replace_bind(proxy, fields(fault))
  use code <- try(affected(statement, held) |> read_server_code)
  case code {
    "08P01" -> run(code, held)
    other -> Error("Expected SQLSTATE 08P01, got " <> other)
  }
}

fn fields(fault) {
  case fault {
    Missing -> <<0:16, 0:16, 0:16>>
    Extra -> <<0:16, 2:16, 1:32, "1":utf8, 1:32, "2":utf8, 0:16>>
    ShortUuid -> <<1:16, 1:16, 1:16, 5:32, 1, 2, 3, 4, 5, 0:16>>
  }
}

fn create_statement(fault) {
  case fault {
    ShortUuid -> query("SELECT $1::uuid") |> parameter(uuid, nil)
    Missing | Extra -> query(select_integer) |> parameter(int, 1)
  }
}
