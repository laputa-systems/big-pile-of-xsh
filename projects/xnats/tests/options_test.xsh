##! Reading CONNECT options. What nats-server accepts is compared in
##! oracle/protocol_test.go.
use options

test absent_and_null_fields_keep_their_value {
  let first = options.read_connect(options.defaults(), "{\"echo\":false,\"verbose\":null,\"x\":[1]}")?
  assert first == options.Options(echo: false, verbose: true, pedantic: true)
  let second = options.read_connect(first, "{\"Verbose\":false,\"PEDANTIC\":false}")?
  assert second == options.Options(echo: false, verbose: false, pedantic: false)
  assert options.read_connect(second, "null")? == second
  assert options.read_connect(second, " { } ")? == second
}

test fields_of_the_wrong_type_are_malformed {
  for text in [
    "",
    "5",
    "[]",
    "\"x\"",
    "{} x",
    "{\"echo\":\"no\"}",
    "{\"headers\":0}",
    "{\"user\":1}",
    "{\"protocol\":\"1\"}",
    "{\"protocol\":1.0}",
    "{\"protocol\":99999999999999999999}",
    "{\"export\":{}}",
    "{\"echo\":true,\"echo\":false}",
    "{\"echo\":true,\"ECHO\":false}",
  ] {
    assert options.read_connect(options.defaults(), text) is Err(.Malformed), text
  }
}

test what_the_broker_cannot_do_is_refused_by_name {
  for item in [
    {text: "{\"protocol\":2}", want: "invalid client protocol"},
    {text: "{\"protocol\":-1}", want: "invalid client protocol"},
    {text: "{\"account\":\"a\"}", want: "Authorization Violation"},
    {text: "{\"new_account\":true}", want: "Authorization Violation"},
    {text: "{\"headers\":false,\"no_responders\":true}", want: "no responders requires headers support"},
  ] {
    if let Err(.Refused as failure) = options.read_connect(options.defaults(), item.text) {
      assert failure.message == item.want, item.text
    } else {
      test.fail(item.text)
    }
  }

  let accepted = "{\"protocol\":1,\"headers\":true,\"no_responders\":true,\"tls_required\":true,\"account\":\"\"}"
  let first = options.read_connect(options.defaults(), accepted)?
  assert first.headers and first.no_responders and first.protocol == 1
  # Fields of an earlier CONNECT stay, so taking headers away needs both.
  assert options.read_connect(first, "{\"headers\":false}") is Err(.Refused)
}
