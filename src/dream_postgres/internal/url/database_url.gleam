//// Database URLs: the parts of a `postgres://` or `postgresql://` URL, read
//// as libpq reads them. The module `dream_postgres/url` gives the public
//// function `parse_database_url`, which makes a config of the parts.

import dream_postgres/error.{
  type UrlFault, type UrlPart, InvalidPercentEncoding, InvalidUrlPort,
  MalformedBracketedHost, MissingScheme, MultipleHosts, ParameterGivenTwice,
  ParameterWithoutValue, UnixSocketHost, UnixSocketNotSupported, UnknownSslMode,
  UnknownSslNegotiation, UnsupportedParameter, UnsupportedScheme,
  UnsupportedSslMode, UrlDatabase, UrlHost, UrlParameters, UrlPassword, UrlUser,
}
import gleam/dict.{type Dict, get, has_key, insert, new}
import gleam/int.{to_string}
import gleam/list.{try_fold}
import gleam/option.{type Option, None, Some, unwrap}
import gleam/result.{map, replace_error, try}
import gleam/string.{contains, reverse, split, split_once}
import gleam/uri.{percent_decode}

/// The parts of a database URL. An empty part is `None`.
pub type DatabaseUrl {
  DatabaseUrl(
    user: Option(String),
    password: Option(String),
    host: Option(String),
    port: Option(Int),
    database: Option(String),
    ssl_mode: SslMode,
    root_certificate: RootCertificate,
    direct_negotiation: Bool,
  )
}

/// The `sslmode` of a URL. A URL with no `sslmode` has `VerifyFull`, the
/// TLS of the default config.
pub type SslMode {
  Disable
  Prefer
  Require
  VerifyCa
  VerifyFull
}

/// The `sslrootcert` of a URL.
pub type RootCertificate {
  /// No `sslrootcert`.
  DefaultRootCertificate
  /// `sslrootcert=system`: the authorities of the operating system.
  SystemRootCertificate
  /// A PEM file of authorities.
  RootCertificateFile(path: String)
}

/// Reads the parts of a database URL.
pub fn parse(url: String) -> Result(DatabaseUrl, UrlFault) {
  use #(scheme, after_scheme) <- try(
    split_once(url, "://") |> replace_error(MissingScheme),
  )
  use Nil <- try(validate_scheme(scheme))
  let #(before_query, query) = split_at_first(after_scheme, "?")
  let #(authority, path) = split_at_first(before_query, "/")
  let #(user_information, host_and_port) = split_at_last(authority, "@")
  use #(user, password) <- try(parse_user_information(user_information))
  use #(host, port) <- try(parse_host_and_port(host_and_port))
  use database <- try(deserialize_part(unwrap(path, ""), UrlDatabase))
  use parameters <- try(parse_parameters(query))
  use ssl_mode <- try(parse_ssl_mode(get(parameters, "sslmode")))
  use direct_negotiation <- try(
    parse_negotiation(get(parameters, "sslnegotiation")),
  )
  Ok(DatabaseUrl(
    user:,
    password:,
    host:,
    port:,
    database:,
    ssl_mode:,
    root_certificate: read_root_certificate(get(parameters, "sslrootcert")),
    direct_negotiation:,
  ))
}

fn validate_scheme(scheme: String) -> Result(Nil, UrlFault) {
  case scheme {
    "postgres" | "postgresql" -> Ok(Nil)
    _ -> Error(UnsupportedScheme(scheme:))
  }
}

// The text before the first separator, and the text after it if the
// separator is there.
fn split_at_first(
  text: String,
  separator: String,
) -> #(String, Option(String)) {
  case split_once(text, separator) {
    Ok(#(before, after)) -> #(before, Some(after))
    Error(Nil) -> #(text, None)
  }
}

// The text before the last separator if the separator is there, and the
// text after it. A password may hold an `@`, so the host follows the last
// one.
fn split_at_last(text: String, separator: String) -> #(Option(String), String) {
  case split_once(reverse(text), separator) {
    Ok(#(reversed_after, reversed_before)) -> #(
      Some(reverse(reversed_before)),
      reverse(reversed_after),
    )
    Error(Nil) -> #(None, text)
  }
}

fn parse_user_information(
  user_information: Option(String),
) -> Result(#(Option(String), Option(String)), UrlFault) {
  let #(user_text, password_text) =
    split_at_first(unwrap(user_information, ""), ":")
  use user <- try(deserialize_part(user_text, UrlUser))
  use password <- try(deserialize_part(unwrap(password_text, ""), UrlPassword))
  Ok(#(user, password))
}

fn parse_host_and_port(
  host_and_port: String,
) -> Result(#(Option(String), Option(Int)), UrlFault) {
  case contains(host_and_port, ","), host_and_port {
    True, _ -> Error(MultipleHosts)
    False, "[" <> bracketed -> parse_bracketed_host(bracketed)
    False, _ -> parse_named_host(host_and_port)
  }
}

// An IPv6 address in square brackets, with an optional port after it.
fn parse_bracketed_host(
  bracketed: String,
) -> Result(#(Option(String), Option(Int)), UrlFault) {
  case split_once(bracketed, "]") {
    Ok(#(address, "")) -> Ok(#(Some(address), None))
    Ok(#(address, ":" <> port_text)) ->
      parse_port(port_text) |> map(create_host_port(_, address))
    Ok(#(_address, _text_after_bracket)) | Error(Nil) ->
      Error(MalformedBracketedHost)
  }
}

fn parse_named_host(
  host_and_port: String,
) -> Result(#(Option(String), Option(Int)), UrlFault) {
  let #(host_text, port_text) = split_at_first(host_and_port, ":")
  use host <- try(deserialize_part(host_text, UrlHost))
  use Nil <- try(validate_host(host))
  use port <- try(parse_port(unwrap(port_text, "")))
  Ok(#(host, port))
}

fn validate_host(host: Option(String)) -> Result(Nil, UrlFault) {
  case host {
    Some("/" <> directory) -> Error(UnixSocketHost(path: "/" <> directory))
    None -> Error(UnixSocketNotSupported)
    Some(_) -> Ok(Nil)
  }
}

// An empty port is the default port, as in libpq. A port is only digits,
// with no sign and no leading zero.
fn parse_port(text: String) -> Result(Option(Int), UrlFault) {
  case text, int.parse(text) |> try(parse_digits(_, text)) {
    "", _ -> Ok(None)
    _, Ok(port) if port >= 1 && port <= 65_535 -> Ok(Some(port))
    _, Ok(_) | _, Error(Nil) -> Error(InvalidUrlPort(port: text))
  }
}

fn parse_digits(port: Int, text: String) -> Result(Int, Nil) {
  case to_string(port) == text {
    True -> Ok(port)
    False -> Error(Nil)
  }
}

// The percent-decoded text, or `None` when it is empty.
fn deserialize_part(
  text: String,
  part: UrlPart,
) -> Result(Option(String), UrlFault) {
  case percent_decode(text) {
    Ok("") -> Ok(None)
    Ok(decoded) -> Ok(Some(decoded))
    Error(Nil) -> Error(InvalidPercentEncoding(part:))
  }
}

fn parse_parameters(
  query: Option(String),
) -> Result(Dict(String, String), UrlFault) {
  case query {
    None -> Ok(new())
    Some(text) ->
      text
      |> split("&")
      |> try_fold(new(), add_parameter)
  }
}

fn add_parameter(
  parameters: Dict(String, String),
  text: String,
) -> Result(Dict(String, String), UrlFault) {
  use #(encoded_name, encoded_value) <- try(
    split_once(text, "=")
    |> replace_error(ParameterWithoutValue(name: text)),
  )
  use name <- try(deserialize_parameter(encoded_name))
  use value <- try(deserialize_parameter(encoded_value))
  use Nil <- try(validate_parameter_name(name))
  case has_key(parameters, name) {
    True -> Error(ParameterGivenTwice(name:))
    False -> Ok(insert(parameters, name, value))
  }
}

fn deserialize_parameter(text: String) -> Result(String, UrlFault) {
  percent_decode(text)
  |> replace_error(InvalidPercentEncoding(part: UrlParameters))
}

// The parameters of libpq that a config has a setting for. A config has no
// connect timeout, so `connect_timeout` is not one of them.
fn validate_parameter_name(name: String) -> Result(Nil, UrlFault) {
  case name {
    "sslmode" | "sslrootcert" | "sslnegotiation" -> Ok(Nil)
    _ -> Error(UnsupportedParameter(name:))
  }
}

fn parse_ssl_mode(mode: Result(String, Nil)) -> Result(SslMode, UrlFault) {
  case mode {
    Ok("disable") -> Ok(Disable)
    Ok("prefer") -> Ok(Prefer)
    Ok("require") -> Ok(Require)
    Ok("verify-ca") -> Ok(VerifyCa)
    Ok("verify-full") | Error(Nil) -> Ok(VerifyFull)
    Ok("allow") -> Error(UnsupportedSslMode(mode: "allow"))
    Ok(unknown) -> Error(UnknownSslMode(mode: unknown))
  }
}

fn parse_negotiation(
  negotiation: Result(String, Nil),
) -> Result(Bool, UrlFault) {
  case negotiation {
    Ok("postgres") | Error(Nil) -> Ok(False)
    Ok("direct") -> Ok(True)
    Ok(unknown) -> Error(UnknownSslNegotiation(negotiation: unknown))
  }
}

fn read_root_certificate(path: Result(String, Nil)) -> RootCertificate {
  case path {
    Error(Nil) -> DefaultRootCertificate
    Ok("system") -> SystemRootCertificate
    Ok(file) -> RootCertificateFile(path: file)
  }
}

fn create_host_port(port, address) {
  #(Some(address), port)
}
