import dream_postgres/listener.{
  type Listener, create_listener_name, named_listener,
}
import dream_postgres/pool.{
  type Connection, create_named_connection, create_pool_name,
}

/// Allocate service names once at startup and build the handles clients keep.
pub fn create_handles() -> #(Connection, Listener) {
  #(
    create_named_connection(create_pool_name("orders")),
    named_listener(create_listener_name("changes")),
  )
}
