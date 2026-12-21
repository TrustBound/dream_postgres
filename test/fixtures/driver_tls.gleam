//// The disposable PostgreSQL servers use a local test CA.

import dream_postgres/config.{AuthorityFile, CheckAuthorityAndHost, TlsRequired}

/// The file of the test CA.
pub const certificate_authority = "test/fixtures/ssl/ca.crt"

/// Require verification of the certificate and the server name.
pub fn verify_full() {
  TlsRequired(
    CheckAuthorityAndHost(AuthorityFile(certificate_authority)),
    False,
  )
}
