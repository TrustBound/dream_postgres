//// Verify the actual binding in the proof that a TLS client sends.
//// The peer computes each expected digest with OTP and its own certificate.
//// The algorithm of the certificate issuer selects the digest.

import dream_postgres/error.{
  AuthorityFileEmpty, CertificateHashFailed, ConnectFailed, TlsFailed,
  UnsupportedSignatureAlgorithm,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/auth_peer.{
  Bound, EcLong, LongNonce, RsaLegacy, RsaPss, RsaShort, check_short_signature,
  read_unsupported_certificate, verify_login,
}
import fixtures/protocol_peer.{authority_failure}

/// Exercise channel binding through the application client over TLS.
pub fn tests() -> TestSuite {
  describe("dream_postgres/internal/driver/channel_binding", [
    group("the hash of each signature algorithm", [
      hash_test("SHA-1 with RSA gives SHA-256", RsaLegacy, 182),
      hash_test("SHA-256 with RSA gives SHA-256", Bound, 182),
      hash_test("SHA-512 with RSA gives SHA-512", LongNonce, 1020),
      hash_test("RSASSA-PSS with SHA-384 gives SHA-384", RsaPss, 202),
      hash_test("RSA with SHA-224 gives SHA-224", RsaShort, 178),
      it("binds ECDSA SHA-224 when TLS accepts that signature", fn() {
        // Act
        let actual = check_short_signature()
        // Assert
        actual
        |> should
        |> be_equal(Ok(True))
        |> or_fail_with("Expected SHA-224 or the TLS signature refusal")
      }),
      hash_test("ECDSA with SHA-384 gives SHA-384", EcLong, 202),
    ]),
    group("certificates without channel binding data", [
      it("refuses an Ed25519 certificate", fn() {
        // Act
        let actual = read_unsupported_certificate()
        // Assert
        actual
        |> should
        |> be_equal(
          Ok(
            ConnectFailed(
              CertificateHashFailed(
                UnsupportedSignatureAlgorithm([1, 3, 101, 112]),
              ),
            ),
          ),
        )
        |> or_fail_with("Expected the Ed25519 object identifier")
      }),
      it("rejects non-certificate bytes before authenticating", fn() {
        // Arrange
        let path = "test/fixtures/ssl/no_certificate.pem"
        // Act
        let actual = authority_failure(path)
        // Assert
        actual
        |> should
        |> be_equal(Ok(ConnectFailed(TlsFailed(AuthorityFileEmpty(path)))))
        |> or_fail_with(
          "Expected unusable certificate material to fail before SCRAM",
        )
      }),
    ]),
  ])
}

fn hash_test(name, profile, size) {
  it(name, fn() {
    // Act
    let result = verify_login(profile, "pencil", "pencil")
    // Assert
    result
    |> should
    |> be_equal(Ok(size))
    |> or_fail_with("Expected a proof bound to the full certificate digest")
  })
}
