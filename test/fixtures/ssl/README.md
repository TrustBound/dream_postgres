# Test certificates for the SSL tests

These files are for the tests only. Never use them for a real server. The private keys are public in this repository, so the certificates protect nothing.

- `ca.crt` and `ca.key`: the test certificate authority (CA), `CN=dream_postgres test CA`.
- `server.crt` and `server.key`: the certificate of the `postgres-ssl` server of `docker-compose.yml`. The test CA signed it. Its only name is `DNS:localhost`, so `localhost` matches it and `127.0.0.1` does not.

Both certificates are valid for 36500 days from 23 November 2026. The commands that made them, run in this folder with OpenSSL 4.1.0:

```sh
openssl req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out ca.crt -days 36500 \
  -subj "/CN=dream_postgres test CA" \
  -addext "basicConstraints=critical,CA:TRUE" \
  -addext "keyUsage=critical,keyCertSign,cRLSign"
openssl req -newkey rsa:2048 -nodes -keyout server.key -out server.csr -subj "/CN=localhost"
printf 'basicConstraints=CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\nsubjectAltName=DNS:localhost\n' > server.ext
openssl x509 -req -in server.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out server.crt -days 36500 -extfile server.ext
rm server.csr server.ext ca.srl
```

The driver tests (`test/driver`) also use:

- `expired.crt` and `expired.key`: a certificate for `localhost` that the test CA signed, valid only from 1 to 2 January 2020, so it has expired. A test server of `test/driver` presents it. It was made in this folder with OpenSSL 4.1.0:

  ```sh
  openssl req -newkey rsa:2048 -nodes -keyout expired.key -out expired.csr -subj "/CN=localhost"
  printf 'basicConstraints=CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\nsubjectAltName=DNS:localhost\n' > expired.ext
  openssl x509 -req -in expired.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out expired.crt -not_before 20200101000000Z -not_after 20200102000000Z -extfile expired.ext
  rm expired.csr expired.ext ca.srl
  ```

- `no_certificate.pem`: a text file with no certificate in it, for the error of a CA file that holds none.
- `unknown_extension.crt` and `unknown_extension.key`: a certificate for `localhost` that the test CA signed, valid for 36500 days from 26 November 2026, with a critical extension (OID `1.3.6.1.4.1.55555.1`) that no TLS library knows, so a certificate check must refuse it. It was made in this folder with OpenSSL 4.1.0:

  ```sh
  openssl req -newkey rsa:2048 -nodes -keyout unknown_extension.key -out ue.csr -subj "/CN=localhost"
  printf 'basicConstraints=CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\nsubjectAltName=DNS:localhost\n1.3.6.1.4.1.55555.1=critical,ASN1:UTF8String:dream_postgres test\n' > ue.ext
  openssl x509 -req -in ue.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out unknown_extension.crt -days 36500 -extfile ue.ext
  rm ue.csr ue.ext ca.srl
  ```

## Certificate purpose

The client.crt fixture shares the public test server key. Its only extended key usage is client authentication. A server presenting it must fail the TLS handshake even with a trusted issuer and matching DNS name. This checks the reason OTP reports for a certificate with the wrong purpose.

```sh
openssl req -new -key server.key -subj /CN=localhost -out fixture.csr
printf 'basicConstraints=CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=clientAuth\nsubjectAltName=DNS:localhost\n' > client.ext
openssl x509 -req -in fixture.csr -CA ca.crt -CAkey ca.key -set_serial 801302 -out client.crt -not_before 20261124000000Z -not_after 21261030000000Z -extfile client.ext
```

## SHA-512 channel binding

The loopback SCRAM peer uses `endpoint_sha512.crt` for the longest channel
binding. It reuses the existing public test key. Recreate the certificate
from this directory with OpenSSL.

```sh
openssl req -new -x509 -key server.key -days 36500 -sha512 -subj /CN=localhost \
  -addext "basicConstraints=critical,CA:FALSE" -addext "extendedKeyUsage=serverAuth" \
  -addext "subjectAltName=DNS:localhost" -out endpoint_sha512.crt
```

## Other channel binding certificates

All endpoint certificates use the same existing test server key and a
localhost subject. The issuer determines the signature algorithm. The
loopback peer requires a full authenticated exchange with the independently
computed certificate digest. No new signing key is stored.

| Fixture | Issuer signature | Expected result |
| --- | --- | --- |
| endpoint_rsa_sha1.crt | RSA with SHA-1 | SHA-256 per RFC 5929 |
| endpoint_rsa_pss_sha384.crt | RSA-PSS with SHA-384 | SHA-384 |
| endpoint_rsa_sha224.crt | Self-signed RSA with SHA-224 | SHA-224 |
| endpoint_ecdsa_sha224.crt | ECDSA with SHA-224 | SHA-224 if accepted, TLS illegal_parameter on OTP 29 |
| endpoint_ecdsa_sha384.crt | ECDSA with SHA-384 | SHA-384 |
| endpoint_ed25519.crt | Ed25519 | Reject the signature identifier |

OpenSSL 4.1.0 signed a request for the test server key with the test RSA CA
or an ephemeral P-256 or Ed25519 issuer. The RSA-PSS fixture uses the digest
length for the salt length. These peers serve only on an IPv4 loopback port.

The malformed authority lists exercise local configuration errors. `broken_entry.pem` contains the existing public test CA followed by a certificate block with three invalid DER bytes. `broken_base64.pem` contains an invalid base64 block. Neither contains a private key.
