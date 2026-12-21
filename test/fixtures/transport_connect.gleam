//// A connection for tests of a separately configured setup deadline.

import dream_postgres/internal/driver/deadline.{create_deadline}
import dream_postgres/internal/driver/transport.{
  type Connection, type TransportConfig, type TransportError, connect,
}

/// Opens a connection whose setup deadline is a minute away, so only the
/// connect timeout of the settings bounds each step.
pub fn connect_with_minute_deadline(
  config: TransportConfig,
) -> Result(Connection, TransportError) {
  connect(config, create_deadline(60_000))
}
