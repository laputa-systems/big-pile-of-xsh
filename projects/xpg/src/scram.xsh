##! The client side of SCRAM-SHA-256 (RFC 5802 and RFC 7677) without channel
##! binding, as PostgreSQL uses it. The hashes come from `crypto`; this module
##! only reads and writes the messages and orders the steps. It does no I/O,
##! and its errors never hold the password or a key.

use crypto

## A login that cannot go on.
export error ScramError = Refused(message: Str)

## The most PBKDF2 rounds a server may ask for. The server picks the count
## before it has proved anything, and the client pays for it. PostgreSQL's default is
## 4,096, and this many take about a tenth of a second.
export const MAX_ITERATIONS = 600000

## What the client sends last, and what it needs to check the server's reply.
export type Proof = {message: Str, server_key: Bytes, transcript: Bytes}

type Challenge = {nonce: Str, salt: Bytes, iterations: Int}

## The client's first message. `nonce` is fresh random text for each login.
## PostgreSQL takes the user from the startup message, so `user` may be empty.
export pure first_message(nonce: Str, user = "") -> Str {
  "n,," + first_bare(nonce, user)
}

pure first_bare(nonce: Str, user: Str) -> Str {
  let name = user.replace("=", with: "=3D").replace(",", with: "=2C")
  f"n={name},r={nonce}"
}

# The value of an attribute such as `r=...`.
pure attribute(part: Str, name: Str) -> Result[Str, ScramError] {
  fail .Refused(f"the server's SCRAM message has no {name}= where it belongs") unless part.starts_with(f"{name}=")
  Ok(part[name.byte_len() + 1..])
}

pure read_challenge(text: Str, nonce: Str) -> Result[Challenge, ScramError] {
  let parts = text.split(",")
  fail .Refused("the server's SCRAM challenge is incomplete") when parts.len() < 3

  let whole = attribute(parts[0], "r")?
  fail .Refused("the server answered another login") unless whole.starts_with(nonce) and whole != nonce

  let salt = attribute(parts[1], "s")?.base64_decode() ?? b""
  fail .Refused("the server's SCRAM salt is not valid") when salt.is_empty()

  let count = attribute(parts[2], "i")?
  let iterations = if count.byte_len() <= 10 { count.parse_int() ?? 0 } else { MAX_ITERATIONS + 1 }
  fail .Refused("the server's SCRAM iteration count is not valid") when iterations < 1
  if iterations > MAX_ITERATIONS {
    fail .Refused(f"the server asks for {count} SCRAM iterations, and this client does at most {MAX_ITERATIONS}")
  }

  Ok(Challenge(nonce: whole, salt:, iterations:))
}

## The client's last message for the server's challenge. A password outside
## printable ASCII is refused, because it would need SASLprep (RFC 4013).
export pure prove(password: Str, nonce: Str, challenge: Str, user = "") -> Result[Proof, ScramError] {
  fail .Refused("the password is empty") when password.is_empty()
  let plain = rx"\A[ -~]+\z".matches(password)
  fail .Refused("the password holds characters outside printable ASCII, which need SASLprep") unless plain

  let given = read_challenge(challenge, nonce)?
  let closing = f"c=biws,r={given.nonce}"
  let transcript = bytes.from_text(first_bare(nonce, user) + "," + challenge + "," + closing)
  let salted = crypto.pbkdf2_hmac_sha256(bytes.from_text(password), given.salt, given.iterations, 32) ?? { |problem|
    fail .Refused(problem.message)
  }
  let client_key = signed(salted, b"Client Key")?
  let signature = raw(client_key.sha256()) |> signed(_, transcript)?
  let server_key = signed(salted, b"Server Key")?
  Ok(Proof(message: closing + ",p=" + xor(client_key, signature).base64(), server_key:, transcript:))
}

## Whether the server's last message shows that it knows the password too.
export pure check(reply: Str, proof: Proof) -> Result[Unit, ScramError] {
  let first = reply.split(",")[0]
  fail .Refused(f"the server refused the login: {first[2..]}") when first.starts_with("e=")

  let tag = attribute(first, "v")?.base64_decode() ?? b""
  let known = crypto.hmac_sha256_verify(proof.server_key, proof.transcript, tag) ?? false
  fail .Refused("the server did not prove that it knows the password") unless known
}

pure signed(key: Bytes, message: Bytes) -> Result[Bytes, ScramError] {
  match crypto.hmac_sha256(key, message) {
    Ok(tag) => Ok(raw(tag))
    Err(problem) => Err(.Refused(problem.message))
  }
}

# A digest gives its bytes only as text.
pure raw(digest: Digest) -> Bytes {
  digest.base64().base64_decode() ?? b""
}

# Two values of 32 bytes.
pure xor(left: Bytes, right: Bytes) -> Bytes {
  bytes.concat(
    [
      bytes.pack_signed(word(left, at).word_xor(word(right, at)), 8, "little") ?? b""
      for at in [0, 8, 16, 24]
    ],
  )
}

pure word(data: Bytes, at: Int) -> Int {
  bytes.unpack_signed(data, at, 8, "little") ?? 0
}
