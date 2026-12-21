//// The type catalog: one gleam_otp actor that knows what each type OID of
//// a server is, for the codecs.
////
//// A catalog keeps two kinds of table:
////
//// - The built-in types, every type with an OID below 16384, shared by all
////   the connections of the pool. PostgreSQL makes these at `initdb`, and
////   no user can make one, also in a transaction (`FirstNormalObjectId` in
////   PostgreSQL's `access/transam.h`), so every session sees the same ones.
//// - The user types, every type with an OID of 16384 or more, one table for
////   each connection, with only the types that this connection looked up.
////   A type that a transaction made is seen only in that session until it
////   commits, so no connection is ever answered from another's table.
////
//// A lookup that does not find its type causes one load, and only one: the
//// load of the built-in types for an OID below 16384, or the lookup of that
//// one type and its parts for any other OID. The caller runs it on its own
//// connection, in its own transaction when it has one, so a type that the
//// caller's transaction made is found before the transaction commits. If
//// the type is still not found after it, the lookup gives `UnknownType`
//// with the OID. In a failed transaction the load fails with the server's
//// error.
////
//// The load runs in the caller's process, never in the catalog's, so
//// lookups of other callers go on during a load. A table of built-in types
//// replaces the catalog's in one step, and only when its load started
//// after the load of the table that it replaces. A table of user types is
//// merged into its own connection's table. The catalog watches each
//// connection that has a table, and drops the table when the connection's
//// process ends.
////
//// How a pool uses the catalog: each pool starts one catalog when it
//// starts, with `start` or as a child of its supervisor with `supervised`,
//// and gives it to each caller with the connection that the caller
//// checked out. A new pool always starts with an empty catalog and never
//// uses the types of an earlier pool.
////
//// This module is internal to Dream Postgres.

import dream_postgres/internal/driver/catalog_table.{
  type CatalogTable, type RowError, create_catalog, empty, find, find_underlying,
  merge,
}
import dream_postgres/internal/driver/connection/call.{type Connection}
import dream_postgres/internal/driver/connection/extended_query.{
  find_type, load_built_in_types,
}
import dream_postgres/internal/driver/connection/outcome.{type Outcome}
import dream_postgres/internal/driver/connection/request_failure.{
  type FixedStatementError,
}
import dream_postgres/internal/driver/deadline.{type RequestDeadline}
import dream_postgres/raw.{type TypeDescription}
import gleam/dict.{type Dict, delete, get, insert, new}
import gleam/erlang/process.{
  type Down, type Monitor, type Pid, type Subject, demonitor_process,
  new_selector, new_subject, select, select_map, select_monitors,
  select_specific_monitor, selector_receive_forever, send,
}
import gleam/option.{type Option, None, Some, to_result}
import gleam/otp/actor.{
  type Initialised, type Next, type StartError, type Started, Started, continue,
  initialised, new_with_initialiser, on_message, returning, selecting,
}
import gleam/otp/supervision.{type ChildSpecification, worker}
import gleam/result.{map_error, try, unwrap}

// Types -----------------------------------------------------------------------

/// A catalog process.
pub opaque type Catalog {
  Catalog(subject: Subject(Message), pid: Pid)
}

/// What the catalog tells its subscriber.
pub type CatalogEvent {
  /// A lookup did not find its type, and its caller loads it: the
  /// built-in types, or the one type and its parts. Each load has the next
  /// number, from 1.
  LoadStarted(load_number: Int)
}

/// Why a lookup gave no description.
pub type CatalogError {
  /// The type is not in the catalog, also after the load that the lookup
  /// caused.
  UnknownType(type_id: Int)
  /// The catalog query failed on the caller's connection.
  LoadFailed(error: FixedStatementError(String))
  /// The rows of the catalog query do not make a table.
  UnreadableCatalog(error: RowError)
  /// The catalog process is gone.
  CatalogProcessDown
}

/// Which description a lookup gives.
type Resolution {
  /// The type as the catalog has it.
  AsNamed
  /// For a domain, the end of its chain of base types.
  ThroughDomains
}

/// Which load a lookup that does not find its type causes.
type Load {
  /// The load of every built-in type, shared by the pool.
  BuiltInTypes
  /// The lookup of one user type and its parts, for one connection.
  UserType
}

type LookupAnswer {
  Found(description: TypeDescription)
  /// The type is not in the table. The caller runs the load, as the load
  /// with this number.
  LoadNeeded(load: Load, load_number: Int)
}

type Message {
  Lookup(
    connection: Pid,
    type_id: Int,
    resolution: Resolution,
    reply: Subject(LookupAnswer),
  )
  InstallBuiltInAndFind(
    load_number: Int,
    table: CatalogTable,
    type_id: Int,
    resolution: Resolution,
    reply: Subject(Option(TypeDescription)),
  )
  RememberAndFind(
    connection: Pid,
    table: CatalogTable,
    type_id: Int,
    resolution: Resolution,
    reply: Subject(Option(TypeDescription)),
  )
  ConnectionDown(monitor: Monitor)
  Stop(reply: Subject(Nil))
}

type State {
  State(
    /// The built-in types, shared by every connection.
    built_in: CatalogTable,
    /// The number of the load that made `built_in`, or 0 before the first.
    installed_load: Int,
    /// The number of the last load that started.
    started_load: Int,
    /// The user types that each connection looked up, by its process.
    user_types: Dict(Pid, CatalogTable),
    /// The watch of each connection that has user types.
    watches: Dict(Monitor, Pid),
    events: Option(Subject(CatalogEvent)),
  )
}

/// The first OID that PostgreSQL gives to an object made after `initdb`.
const first_user_type_id = 16_384

/// How long the catalog's start may take. Its start does no input or
/// output.
const start_timeout_milliseconds = 5000

/// What a caller looks up, and where.
type TypeLookup {
  TypeLookup(
    connection: Connection(String),
    type_id: Int,
    deadline: RequestDeadline,
    resolution: Resolution,
  )
}

// Starting and stopping -------------------------------------------------------

/// Starts an empty catalog process, linked to the caller.
///
/// ## Parameters
///
/// - `events`: where the catalog tells of each load, or `None`
///
/// ## Returns
///
/// - `Ok(Catalog)`: the catalog, with no type yet
/// - `Error(actor.StartError)`: the process did not start
pub fn start(
  events: Option(Subject(CatalogEvent)),
) -> Result(Catalog, StartError) {
  start_process(events) |> result.map(started_catalog)
}

/// The catalog as a child of a gleam_otp supervisor, for example the
/// supervisor of a pool.
///
/// ## Parameters
///
/// - `events`: where the catalog tells of each load, or `None`
///
/// ## Returns
///
/// A worker child that starts an empty catalog. A restart starts an empty
/// catalog too.
pub fn supervised(
  events: Option(Subject(CatalogEvent)),
) -> ChildSpecification(Catalog) {
  worker(fn() { start_process(events) })
}

/// Stops the catalog process.
///
/// ## Parameters
///
/// - `catalog`: the catalog to stop
///
/// ## Returns
///
/// `Nil`, also when the process is gone already.
pub fn stop(catalog: Catalog) -> Nil {
  ask(catalog, Stop) |> unwrap(Nil)
}

// Lookups ---------------------------------------------------------------------

/// The description of a type, as the server's catalog has it. A domain is
/// a `Domain` with the OID of its own base type.
///
/// ## Parameters
///
/// - `catalog`: the catalog of the pool
/// - `connection`: the caller's connection, for a load
/// - `type_id`: the type OID
/// - `deadline`: how long the catalog query of a load may take, or
///   `Unbounded` to wait until the server answers
///
/// ## Returns
///
/// - `Ok(TypeDescription)`: the schema, the name, the kind and the parts
/// - `Error(CatalogError)`: the type is unknown, the load failed, or the
///   catalog is gone
pub fn describe(
  catalog: Catalog,
  type_id: Int,
  deadline: RequestDeadline,
  connection: Connection(String),
) -> Result(TypeDescription, CatalogError) {
  load_type_with_resolution(catalog, type_id, deadline, AsNamed, connection)
}

/// The description of the type that holds the values of a type: for a
/// domain, the first type of its chain of base types that is not a domain,
/// and for any other type, the type itself.
///
/// ## Parameters
///
/// - `catalog`: the catalog of the pool
/// - `connection`: the caller's connection, for a load
/// - `type_id`: the type OID
/// - `deadline`: how long the catalog query of a load may take, or
///   `Unbounded` to wait until the server answers
///
/// ## Returns
///
/// - `Ok(TypeDescription)`: the description of the underlying type
/// - `Error(CatalogError)`: the type is unknown, the load failed, or the
///   catalog is gone
pub fn load_underlying_type(
  catalog: Catalog,
  type_id: Int,
  deadline: RequestDeadline,
  connection: Connection(String),
) -> Result(TypeDescription, CatalogError) {
  load_type_with_resolution(
    catalog,
    type_id,
    deadline,
    ThroughDomains,
    connection,
  )
}

fn start_process(
  events: Option(Subject(CatalogEvent)),
) -> Result(Started(Catalog), StartError) {
  new_with_initialiser(start_timeout_milliseconds, initialise(_, events))
  |> on_message(handle_message)
  |> actor.start
  |> result.map(with_catalog)
}

fn initialise(
  subject: Subject(Message),
  events: Option(Subject(CatalogEvent)),
) -> Result(Initialised(State, Message, Subject(Message)), String) {
  let state =
    State(
      built_in: empty(),
      installed_load: 0,
      started_load: 0,
      user_types: new(),
      watches: new(),
      events:,
    )
  let selector =
    new_selector()
    |> select(subject)
    |> select_monitors(handle_connection_down)
  initialised(state)
  |> selecting(selector)
  |> returning(subject)
  |> Ok
}

fn handle_connection_down(down: Down) -> Message {
  ConnectionDown(down.monitor)
}

fn with_catalog(started: Started(Subject(Message))) -> Started(Catalog) {
  Started(
    pid: started.pid,
    data: Catalog(subject: started.data, pid: started.pid),
  )
}

fn started_catalog(started: Started(Catalog)) -> Catalog {
  started.data
}

fn load_type_with_resolution(
  catalog: Catalog,
  type_id: Int,
  deadline: RequestDeadline,
  resolution: Resolution,
  connection: Connection(String),
) -> Result(TypeDescription, CatalogError) {
  let lookup = TypeLookup(connection:, type_id:, deadline:, resolution:)
  use answer <- try(
    ask(catalog, Lookup(connection.pid, type_id, resolution, _)),
  )
  handle_resolved_type(answer, catalog, lookup)
}

/// Runs the load of the built-in types, gives the table to the catalog, and
/// looks up the type again in the catalog's built-in types.
fn load_built_in_and_find(
  catalog: Catalog,
  lookup: TypeLookup,
  load_number: Int,
) -> Result(TypeDescription, CatalogError) {
  use table <- try(
    lookup.connection
    |> load_built_in_types(lookup.deadline, _)
    |> map_error(LoadFailed)
    |> try(parse_table),
  )
  ask(catalog, InstallBuiltInAndFind(
    load_number,
    table,
    lookup.type_id,
    lookup.resolution,
    _,
  ))
  |> try(to_result(_, UnknownType(lookup.type_id)))
}

/// Looks up the one type and its parts on the caller's connection, gives
/// the table to the catalog for this connection, and looks up the type
/// again in this connection's user types.
fn find_catalog_entry(
  catalog: Catalog,
  lookup: TypeLookup,
) -> Result(TypeDescription, CatalogError) {
  use table <- try(
    lookup.connection
    |> find_type(lookup.type_id, lookup.deadline, _)
    |> map_error(LoadFailed)
    |> try(parse_table),
  )
  ask(catalog, RememberAndFind(
    lookup.connection.pid,
    table,
    lookup.type_id,
    lookup.resolution,
    _,
  ))
  |> try(to_result(_, UnknownType(lookup.type_id)))
}

fn parse_table(outcome: Outcome(String)) -> Result(CatalogTable, CatalogError) {
  create_catalog(outcome.result.rows) |> map_error(UnreadableCatalog)
}

/// Sends a message to the catalog and waits for the answer, or for the
/// end of the process. The catalog answers each message at once, with no
/// input or output, so the wait has no timeout.
fn ask(
  catalog: Catalog,
  make: fn(Subject(reply)) -> Message,
) -> Result(reply, CatalogError) {
  let answers = new_subject()
  let monitor = process.monitor(catalog.pid)
  send(catalog.subject, make(answers))
  let answer =
    new_selector()
    |> select_map(answers, Ok)
    |> select_specific_monitor(monitor, handle_catalog_down)
    |> selector_receive_forever
  demonitor_process(monitor)
  answer
}

fn handle_catalog_down(_down: Down) -> Result(reply, CatalogError) {
  Error(CatalogProcessDown)
}

// The process -----------------------------------------------------------------

fn handle_message(state: State, message: Message) -> Next(State, Message) {
  case message {
    Lookup(connection:, type_id:, resolution:, reply:) ->
      continue(find_catalog_type(state, connection, type_id, resolution, reply))
    InstallBuiltInAndFind(load_number:, table:, type_id:, resolution:, reply:) ->
      handle_loaded_catalog(
        state,
        load_number,
        table,
        reply,
        type_id,
        resolution,
      )
    RememberAndFind(connection:, table:, type_id:, resolution:, reply:) ->
      handle_loaded_type(state, connection, table, type_id, resolution, reply)
    ConnectionDown(monitor:) -> continue(forget(state, monitor))
    Stop(reply:) -> stop_catalog(reply)
  }
}

/// Answers with the description, or with the load that a caller runs.
fn find_catalog_type(
  state: State,
  connection: Pid,
  type_id: Int,
  resolution: Resolution,
  reply: Subject(LookupAnswer),
) -> State {
  let #(table, load) = get_table_for(state, connection, type_id)
  case find_in(table, type_id, resolution) {
    Some(description) -> {
      send(reply, Found(description))
      state
    }
    None -> {
      let load_number = state.started_load + 1
      option.map(state.events, send(_, LoadStarted(load_number)))
      send(reply, LoadNeeded(load, load_number))
      State(..state, started_load: load_number)
    }
  }
}

/// The table that holds a type, and the load that fills it.
fn get_table_for(
  state: State,
  connection: Pid,
  type_id: Int,
) -> #(CatalogTable, Load) {
  case type_id < first_user_type_id {
    True -> #(state.built_in, BuiltInTypes)
    False -> #(get_user_types_of(state, connection), UserType)
  }
}

fn get_user_types_of(state: State, connection: Pid) -> CatalogTable {
  get(state.user_types, connection)
  |> unwrap(empty())
}

/// The table replaces the built-in types only when its load started after
/// the load of the built-in types that the catalog has.
fn add_built_in_types(
  state: State,
  load_number: Int,
  table: CatalogTable,
) -> State {
  case load_number > state.installed_load {
    True -> State(..state, built_in: table, installed_load: load_number)
    False -> state
  }
}

/// Merges the table into the connection's user types. The first table of a
/// connection starts a watch of its process.
fn remember(state: State, connection: Pid, table: CatalogTable) -> State {
  case get(state.user_types, connection) {
    Ok(user_types) ->
      State(
        ..state,
        user_types: insert(
          state.user_types,
          connection,
          merge(user_types, table),
        ),
      )
    Error(Nil) -> watch(state, connection, table)
  }
}

fn watch(state: State, connection: Pid, table: CatalogTable) -> State {
  let monitor = process.monitor(connection)
  State(
    ..state,
    user_types: insert(state.user_types, connection, table),
    watches: insert(state.watches, monitor, connection),
  )
}

/// Drops the user types of a connection whose process ended.
fn forget(state: State, monitor: Monitor) -> State {
  let connection = get(state.watches, monitor)
  State(
    ..state,
    user_types: result.map(connection, delete(state.user_types, _))
      |> unwrap(state.user_types),
    watches: delete(state.watches, monitor),
  )
}

fn find_in(
  table: CatalogTable,
  type_id: Int,
  resolution: Resolution,
) -> Option(TypeDescription) {
  case resolution {
    AsNamed -> find(table, type_id)
    ThroughDomains -> find_underlying(table, type_id)
  }
}

fn handle_resolved_type(
  answer: LookupAnswer,
  catalog: Catalog,
  lookup: TypeLookup,
) {
  case answer {
    Found(description:) -> Ok(description)
    LoadNeeded(load: BuiltInTypes, load_number:) ->
      load_built_in_and_find(catalog, lookup, load_number)
    LoadNeeded(load: UserType, load_number: _) ->
      find_catalog_entry(catalog, lookup)
  }
}

fn handle_loaded_catalog(
  state: State,
  load_number: Int,
  table: CatalogTable,
  reply: Subject(Option(TypeDescription)),
  type_id: Int,
  resolution: Resolution,
) {
  let state = add_built_in_types(state, load_number, table)
  send(reply, find_in(state.built_in, type_id, resolution))
  continue(state)
}

fn handle_loaded_type(
  state: State,
  connection: Pid,
  table: CatalogTable,
  type_id: Int,
  resolution: Resolution,
  reply: Subject(Option(TypeDescription)),
) {
  let state = remember(state, connection, table)
  let found = find_in(get_user_types_of(state, connection), type_id, resolution)
  send(reply, found)
  continue(state)
}

fn stop_catalog(reply: Subject(Nil)) {
  send(reply, Nil)
  actor.stop()
}
