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
  type CatalogTable, type RowError, find, find_underlying, merge,
}
import dream_postgres/internal/driver/connection/call.{type Connection}
import dream_postgres/internal/driver/connection/extended_query as connection_extended_query
import dream_postgres/internal/driver/connection/outcome.{type Outcome}
import dream_postgres/internal/driver/connection/request_failure.{
  type FixedStatementError,
}
import dream_postgres/internal/driver/deadline.{type RequestDeadline}
import dream_postgres/raw.{type TypeDescription}
import gleam/dict.{type Dict}
import gleam/erlang/process.{type Down, type Monitor, type Pid, type Subject}
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/otp/supervision.{type ChildSpecification}
import gleam/result.{map_error, try}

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
) -> Result(Catalog, actor.StartError) {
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
  supervision.worker(fn() { start_process(events) })
}

fn start_process(
  events: Option(Subject(CatalogEvent)),
) -> Result(actor.Started(Catalog), actor.StartError) {
  actor.new_with_initialiser(start_timeout_milliseconds, initialise(_, events))
  |> actor.on_message(handle_message)
  |> actor.start
  |> result.map(with_catalog)
}

/// How long the catalog's start may take. Its start does no input or
/// output.
const start_timeout_milliseconds = 5000

fn initialise(
  subject: Subject(Message),
  events: Option(Subject(CatalogEvent)),
) -> Result(actor.Initialised(State, Message, Subject(Message)), String) {
  let state =
    State(
      built_in: catalog_table.empty(),
      installed_load: 0,
      started_load: 0,
      user_types: dict.new(),
      watches: dict.new(),
      events:,
    )
  let selector =
    process.new_selector()
    |> process.select(subject)
    |> process.select_monitors(connection_down)
  actor.initialised(state)
  |> actor.selecting(selector)
  |> actor.returning(subject)
  |> Ok
}

fn connection_down(down: Down) -> Message {
  ConnectionDown(down.monitor)
}

fn with_catalog(
  started: actor.Started(Subject(Message)),
) -> actor.Started(Catalog) {
  actor.Started(
    pid: started.pid,
    data: Catalog(subject: started.data, pid: started.pid),
  )
}

fn started_catalog(started: actor.Started(Catalog)) -> Catalog {
  started.data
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
  ask(catalog, Stop) |> result.unwrap(Nil)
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
  connection: Connection(String),
  type_id: Int,
  deadline: RequestDeadline,
) -> Result(TypeDescription, CatalogError) {
  describe_with(catalog, connection, type_id, deadline, AsNamed)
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
pub fn describe_underlying(
  catalog: Catalog,
  connection: Connection(String),
  type_id: Int,
  deadline: RequestDeadline,
) -> Result(TypeDescription, CatalogError) {
  describe_with(catalog, connection, type_id, deadline, ThroughDomains)
}

fn describe_with(
  catalog: Catalog,
  connection: Connection(String),
  type_id: Int,
  deadline: RequestDeadline,
  resolution: Resolution,
) -> Result(TypeDescription, CatalogError) {
  let lookup = TypeLookup(connection:, type_id:, deadline:, resolution:)
  use answer <- try(
    ask(catalog, Lookup(connection.pid, type_id, resolution, _)),
  )
  case answer {
    Found(description:) -> Ok(description)
    LoadNeeded(load: BuiltInTypes, load_number:) ->
      load_built_in_and_find(catalog, lookup, load_number)
    LoadNeeded(load: UserType, load_number: _) ->
      look_up_and_find(catalog, lookup)
  }
}

/// What a caller looks up, and where.
type TypeLookup {
  TypeLookup(
    connection: Connection(String),
    type_id: Int,
    deadline: RequestDeadline,
    resolution: Resolution,
  )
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
    |> connection_extended_query.load_built_in_types(lookup.deadline)
    |> map_error(LoadFailed)
    |> try(read_table),
  )
  ask(catalog, InstallBuiltInAndFind(
    load_number,
    table,
    lookup.type_id,
    lookup.resolution,
    _,
  ))
  |> try(option.to_result(_, UnknownType(lookup.type_id)))
}

/// Looks up the one type and its parts on the caller's connection, gives
/// the table to the catalog for this connection, and looks up the type
/// again in this connection's user types.
fn look_up_and_find(
  catalog: Catalog,
  lookup: TypeLookup,
) -> Result(TypeDescription, CatalogError) {
  use table <- try(
    lookup.connection
    |> connection_extended_query.look_up_type(lookup.type_id, lookup.deadline)
    |> map_error(LoadFailed)
    |> try(read_table),
  )
  ask(catalog, RememberAndFind(
    lookup.connection.pid,
    table,
    lookup.type_id,
    lookup.resolution,
    _,
  ))
  |> try(option.to_result(_, UnknownType(lookup.type_id)))
}

fn read_table(outcome: Outcome(String)) -> Result(CatalogTable, CatalogError) {
  catalog_table.from_rows(outcome.result.rows) |> map_error(UnreadableCatalog)
}

/// Sends a message to the catalog and waits for the answer, or for the
/// end of the process. The catalog answers each message at once, with no
/// input or output, so the wait has no timeout.
fn ask(
  catalog: Catalog,
  make: fn(Subject(reply)) -> Message,
) -> Result(reply, CatalogError) {
  let answers = process.new_subject()
  let monitor = process.monitor(catalog.pid)
  process.send(catalog.subject, make(answers))
  let answer =
    process.new_selector()
    |> process.select_map(answers, Ok)
    |> process.select_specific_monitor(monitor, catalog_down)
    |> process.selector_receive_forever
  process.demonitor_process(monitor)
  answer
}

fn catalog_down(_down: Down) -> Result(reply, CatalogError) {
  Error(CatalogProcessDown)
}

// The process -----------------------------------------------------------------

fn handle_message(
  state: State,
  message: Message,
) -> actor.Next(State, Message) {
  case message {
    Lookup(connection:, type_id:, resolution:, reply:) ->
      actor.continue(look_up(state, connection, type_id, resolution, reply))
    InstallBuiltInAndFind(load_number:, table:, type_id:, resolution:, reply:) -> {
      let state = install_built_in(state, load_number, table)
      process.send(reply, find_in(state.built_in, type_id, resolution))
      actor.continue(state)
    }
    RememberAndFind(connection:, table:, type_id:, resolution:, reply:) -> {
      let state = remember(state, connection, table)
      let found = find_in(user_types_of(state, connection), type_id, resolution)
      process.send(reply, found)
      actor.continue(state)
    }
    ConnectionDown(monitor:) -> actor.continue(forget(state, monitor))
    Stop(reply:) -> {
      process.send(reply, Nil)
      actor.stop()
    }
  }
}

/// Answers with the description, or with the load that a caller runs.
fn look_up(
  state: State,
  connection: Pid,
  type_id: Int,
  resolution: Resolution,
  reply: Subject(LookupAnswer),
) -> State {
  let #(table, load) = table_for(state, connection, type_id)
  case find_in(table, type_id, resolution) {
    Some(description) -> {
      process.send(reply, Found(description))
      state
    }
    None -> {
      let load_number = state.started_load + 1
      option.map(state.events, process.send(_, LoadStarted(load_number)))
      process.send(reply, LoadNeeded(load, load_number))
      State(..state, started_load: load_number)
    }
  }
}

/// The table that holds a type, and the load that fills it.
fn table_for(
  state: State,
  connection: Pid,
  type_id: Int,
) -> #(CatalogTable, Load) {
  case type_id < first_user_type_id {
    True -> #(state.built_in, BuiltInTypes)
    False -> #(user_types_of(state, connection), UserType)
  }
}

fn user_types_of(state: State, connection: Pid) -> CatalogTable {
  dict.get(state.user_types, connection)
  |> result.unwrap(catalog_table.empty())
}

/// The table replaces the built-in types only when its load started after
/// the load of the built-in types that the catalog has.
fn install_built_in(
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
  case dict.get(state.user_types, connection) {
    Ok(user_types) ->
      State(
        ..state,
        user_types: dict.insert(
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
    user_types: dict.insert(state.user_types, connection, table),
    watches: dict.insert(state.watches, monitor, connection),
  )
}

/// Drops the user types of a connection whose process ended.
fn forget(state: State, monitor: Monitor) -> State {
  let connection = dict.get(state.watches, monitor)
  State(
    ..state,
    user_types: result.map(connection, dict.delete(state.user_types, _))
      |> result.unwrap(state.user_types),
    watches: dict.delete(state.watches, monitor),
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
