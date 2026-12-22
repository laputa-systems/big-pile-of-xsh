##! What a client asks for in CONNECT. Pure: the server applies the result.

const FLAGS = ["echo", "verbose", "pedantic", "tls_required", "new_account", "headers", "no_responders"]
const TEXTS = [
  "nkey",
  "jwt",
  "sig",
  "auth_token",
  "user",
  "pass",
  "name",
  "lang",
  "version",
  "account",
  "remote_account",
  "proxy_sig",
]

## Options that change what the broker sends to one client.
export type Options = {
  echo: Bool,
  verbose: Bool,
  pedantic: Bool,
  headers: Bool = false,
  no_responders: Bool = false,
  protocol: Int = 0,
}

## What nats-server assumes until a CONNECT says otherwise.
export pure defaults() -> Options {
  Options(echo: true, verbose: true, pedantic: true)
}

## Why a CONNECT is not accepted. `Refused` carries the text for the client:
## the options are well formed but not available here.
export error OptionsError = Malformed(message: Str) | Refused(message: Str)

## Reads the JSON of one CONNECT over the options of an earlier one. As in
## nats-server, absent and null fields keep their value, field names match in
## any case, unknown fields are ignored and a wrong type is an error.
export pure read_connect(before: Options, text: Str) -> Result[Options, OptionsError] {
  var flags: Map[Bool] = {}
  var protocol = before.protocol
  var account = ""
  match json.decode(text) {
    Ok(document) => {
      match document {
        fields is Record => {
          var seen: Set[Str] = set.empty()
          for key in fields.keys() {
            let name = key.lower()
            fail .Malformed(f"{name} is given twice") when name in seen
            seen = seen.add(name)
            let value = fields[key]
            continue when value is (_ is Null)
            if name in FLAGS {
              if let flag is Bool = value {
                flags = flags.set(name, flag)
              } else {
                fail .Malformed(f"{name} is not a boolean")
              }
            } else if name in TEXTS {
              if let given is Str = value {
                if name == "account" { account = given }
              } else {
                fail .Malformed(f"{name} is not a string")
              }
            } else if name == "protocol" {
              if let number is Int = value {
                protocol = number
              } else {
                fail .Malformed("protocol is not an integer")
              }
            } else if name == "import" or name == "export" {
              fail .Malformed(f"{name} is for servers only")
            }
          }
        }
        _ is Null => {}
        else => fail .Malformed("not an object")
      }
    }
    Err(failure) => fail .Malformed(failure.message)
  }

  fail .Refused("Authorization Violation") when (flags.get("new_account") ?? false) or ! account.is_empty()
  fail .Refused("invalid client protocol") when protocol < 0 or protocol > 1
  let headers = flags.get("headers") ?? before.headers
  let no_responders = flags.get("no_responders") ?? before.no_responders
  fail .Refused("no responders requires headers support") when no_responders and ! headers
  Ok(
    Options(
      echo: flags.get("echo") ?? before.echo,
      verbose: flags.get("verbose") ?? before.verbose,
      pedantic: flags.get("pedantic") ?? before.pedantic,
      headers:,
      no_responders:,
      protocol:,
    ),
  )
}
