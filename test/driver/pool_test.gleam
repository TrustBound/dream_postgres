//// Pool capacity, session recovery and the lifecycle of supervised
//// connections. Each scenario owns its sessions and any proxies.

import dream_test/suite.{type TestSuite, group}
import driver/member_health_test
import driver/pool_capacity_test
import driver/pool_fault_test
import driver/pool_lifetime_test
import driver/pool_rollback_test

/// Exercise the pool through public client operations.
pub fn tests() -> TestSuite {
  group("dream_postgres/internal/driver/pool", [
    pool_capacity_test.tests(),
    pool_lifetime_test.tests(),
    pool_fault_test.tests(),
    member_health_test.tests(),
    pool_rollback_test.tests(),
  ])
}
