##! Logins that a real server never answers this way: a server that skips a step, claims a
##! wrong proof, or slips in bytes before TLS starts. `login_check.xsh` has the real ones.

use net
use src.pg

const READY = b"Z\0\0\0\x05I"

const OFFER = "SCRAM-SHA-256-PLUS\0SCRAM-SHA-256\0\0"

proc told(result: Result[pg.PgConn, pg.PgError]) -> Str {
  match result {
    Ok(conn) => {
      let _ = pg.close(conn)
      "ok"
    }
    Err(.Auth {message}) => f"auth: {message}"
    Err(.Tls {message}) => f"tls: {message}"
    Err(.Server {code, ..}) => f"server: {code}"
    Err(problem) => f"other: {problem.message}"
  }
}

# A backend that reads something before each reply. It ends when the client leaves.
proc against(replies: List[Bytes], password: Str? = "pencil", tls: pg.Tls? = null) -> Result[Str] {
  let listener = net.listen("127.0.0.1", 0)?
  let outcomes = ["server", "client"] |> par-map(jobs: 2) { |role|
    if role == "server" {
      let sock = listener.accept(timeout: 5s)?
      for reply in replies {
        let _ = sock.recv(4096, timeout: 5s)?
        break when sock.send(reply) is Err(_)
      }

      let _ = sock.recv(4096, timeout: 5s)
      let _ = sock.close()
      ""
    } else {
      told(pg.connect("127.0.0.1", listener.port, "xpg", "db", password:, tls:))
    }
  } |> collect()
  outcomes[1]
}

pure auth(code: Int, data = "") -> Bytes {
  pg.framed_message("R", bytes.concat([pg.i32_bytes(code) ?? b"", bytes.from_text(data)])) ?? b""
}

proc refused(outcome: Str, expected: Str) {
  assert outcome.starts_with("auth: ") and expected in outcome, outcome
}

test a_server_that_asks_nothing_is_accepted {
  assert against([bytes.concat([auth(0), READY])])? == "ok"
}

test a_login_cannot_be_cut_short {
  refused(against([auth(10, data: OFFER), bytes.concat([auth(0), READY])])?, "before it proved")
  refused(against([auth(10, data: OFFER), auth(12, data: "v=AAAA")])?, "before it proved")
  refused(against([READY])?, "without a login")
  refused(against([auth(11, data: "r=x,s=W22Z,i=1")])?, "not under way")
  refused(against([bytes.concat([auth(0), auth(10, data: OFFER)])])?, "after the login")
}

test a_challenge_for_another_login_is_refused {
  refused(against([auth(10, data: OFFER), auth(11, data: "r=other,s=W22Z,i=4096")])?, "another login")
}

test only_scram_answers_a_request_for_a_password {
  refused(against([auth(10, data: OFFER)], password: null)?, "none was given")
  refused(against([auth(10, data: "SCRAM-SHA-256-PLUS\0\0")])?, "no SCRAM-SHA-256")
  refused(against([auth(3)])?, "cleartext")
  refused(against([auth(5, data: "salt")])?, "MD5")
}

test there_is_no_way_back_from_tls {
  let tls = pg.Tls(server_name: "localhost")
  for case in [
    {reply: b"N", reason: "does not offer TLS"},
    {reply: b"E\0\0\0\x05", reason: "did not understand"},
    # Bytes after the answer were sent without protection. They may look like a finished
    # login, and the client must never take them for one.
    {reply: bytes.concat([b"S", auth(0), READY]), reason: "failed"},
  ] {
    let outcome = against([case.reply], tls:)?
    assert outcome.starts_with("tls: ") and case.reason in outcome, outcome
  }
}
