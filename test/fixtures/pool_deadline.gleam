//// The public send, health and shutdown deadlines are each five seconds.
//// Only tests waiting out one of those deadlines need extra runner time.

import dream_test/types.{Test}
import gleam/option.{Some}

/// Allow time for initial login, the actual pool deadline and verification.
pub fn set_pool_deadline(node) {
  case node {
    Test(..) -> Test(..node, timeout_ms: Some(15_000))
    other -> other
  }
}
