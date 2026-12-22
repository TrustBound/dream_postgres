# Connect with TLS

[README](../../README.md) > [Guides](../../README.md#guides) > Connect with TLS

When your app connects to a database it needs to know who is on the other end. The default checks both the certificate chain and the server name. Keep those checks when you use a private certificate authority.

## Table of Contents

- [Choose a mode](#choose-a-mode)
- [Trust a private authority](#trust-a-private-authority)
- [Fix a connection failure](#fix-a-connection-failure)
- [Fix a URL or login failure](#fix-a-url-or-login-failure)
- [Where to go next](#where-to-go-next)

## Choose a mode

`tls` sets how each connection uses TLS. The `Tls` type has three values:

| Value | What it does |
|---|---|
| `TlsOff` | Plain TCP. Use it only on a network that nobody else can read. |
| `TlsPreferred` | TLS when the server has it, and plain TCP when the server refuses it. The certificate is not checked. |
| `TlsRequired(check:, direct:)` | TLS, or no connection. `check` says how to check the certificate. |

`check` is a `CertificateCheck`:

| Value | What it checks |
|---|---|
| `NoCertificateCheck` | Nothing. Only the traffic is encrypted. |
| `CheckAuthority(authorities)` | One of the authorities signed the certificate. |
| `CheckAuthorityAndHost(authorities)` | One of the authorities signed the certificate, and the certificate names the host of the config. |

The authorities are `SystemAuthorities` (the authorities of the operating system), `AuthorityFile(path)` (a PEM file), or `AuthorityCertificates(certificates)` (DER certificates as bit arrays).

With `direct: True`, the connection starts TLS at once and does not ask the server first. PostgreSQL 17 and later accept this.

These settings follow the `sslmode` and `sslnegotiation` settings of libpq:

| libpq | Dream Postgres |
|---|---|
| `sslmode=disable` | `TlsOff` |
| `sslmode=prefer` | `TlsPreferred` |
| `sslmode=require` | `TlsRequired(check: NoCertificateCheck, direct: False)` |
| `sslmode=verify-ca` | `TlsRequired(check: CheckAuthority(..), direct: False)` |
| `sslmode=verify-full` | `TlsRequired(check: CheckAuthorityAndHost(..), direct: False)` |
| `sslnegotiation=direct` | `TlsRequired(.., direct: True)` |

The default is `TlsRequired(check: CheckAuthorityAndHost(SystemAuthorities), direct: False)`, the same as `verify-full`. A server with no TLS, or with a certificate that the system does not trust, gives no connection.

## Trust a private authority

Mount the authority's public certificate in PEM format where the app can read it. Keep the signing key off the app host. Use the DNS name on the server certificate as the host. For a URL, set `sslmode=verify-full` and set `sslrootcert` to the file path. With the config API, pass that path to this function.

### Check the certificate against your own authority <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/test/snippets/verified_tls.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_postgres/config.{
  type Config, AuthorityFile, CheckAuthorityAndHost, TlsRequired, tls,
}

/// Requires TLS, and checks the certificate of the server: an authority of
/// the file must sign it, and it must name the host of the config.
pub fn verified_tls(config: Config, authority_file: String) -> Config {
  config
  |> tls(TlsRequired(
    check: CheckAuthorityAndHost(AuthorityFile(authority_file)),
    direct: False,
  ))
}
```

The test of this example connects to a test server with a certificate from a test authority. The other examples of the guides use `TlsOff`, because the local test server of most tests has no certificate.

## Fix a connection failure

Look at the reason inside `TlsFailed`. For errors before the handshake, check the endpoint with the database administrator before trusting any answer.

| Reason | What to do |
|---|---|
| `ServerHasNoTls` | Check the port and enable TLS on the database or its proxy. |
| `UnknownAuthority` | Serve the intermediate certificates and trust the issuing authority on the app host. |
| `CertificateExpired` | Verify the clocks and renew the expired certificate. Reload the server certificate. |
| `CertificateHostMismatch` | Connect to a name in the certificate or issue a certificate that covers the intended name. |
| `AuthorityFileUnreadable(path, reason)` | Use the reported operating system reason to correct the mount, path or read access for the app user. |
| `AuthorityFileEmpty(path)` | Supply a PEM file containing the trusted certificate. Check the file inside the running app's environment. |
| `TlsRequestAnsweredWithError` | Inspect the database logs and proxy configuration. The client discards text from this unauthenticated reply. |
| `UnexpectedTlsAnswer(answer_byte)` | Check that the port speaks the PostgreSQL protocol and the proxy supports the selected negotiation mode. |
| `BytesBeforeTlsHandshake` | Stop using the suspect endpoint. Investigate the server and any intermediary that injected bytes before the handshake. |
| `TlsAlert(name)` | Match the alert with the server log. Check the certificate chain and the TLS versions and algorithms both sides support. |

If an established connection ends with `TlsAlertRaised(alert)`, check the peer's log at the time of the alert. Establish the outcome of an interrupted write before attempting it again.

## Fix a URL or login failure

| Reason | What to do |
|---|---|
| `UnknownSslMode` or `UnsupportedSslMode` | Choose a mode from the table above. The client does not support `allow`. |
| `UnknownSslNegotiation` | Use `postgres` or, on a server that supports it, `direct`. |
| `DirectNegotiationNeedsRequiredTls` | Pair direct negotiation with a mode that requires encryption, such as `verify-full`. |
| `RootCertificateNeedsCertificateCheck` | Set `verify-full` when supplying a root certificate. |
| `SystemRootCertificateNeedsVerifyFull` | Use `verify-full` with `sslrootcert=system`. |
| `ChannelBindingRequiresTls` or `ChannelBindingOfferedWithoutTls` | Connect with verified TLS. Check where the proxy terminates encryption. |
| `ChannelBindingNotOffered` | Verify that the intended endpoint offers SCRAM-SHA-256-PLUS over TLS. Check the login method and proxy support. |
| `CertificateHashFailed(InvalidCertificate)` | Replace the malformed X.509 certificate and check what the endpoint actually serves. |
| `CertificateHashFailed(UnsupportedSignatureAlgorithm(..))` | Ask the issuer for a certificate whose signature algorithm supports channel binding on the client. |

## Where to go next

See [Connecting to PostgreSQL](connecting.md#connect-with-a-url) to supply a URL and [Pool tuning](pool-tuning.md) to distinguish connection time from time in the queue.
