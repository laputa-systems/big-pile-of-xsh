use src.scram

const NONCE = "rOprNGfwEbeRWgbNEkqO"

const CHALLENGE = "r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096"

proc refused(result: Result[Any, scram.ScramError], expected: Str) {
  if let Err(.Refused {message}) = result {
    assert expected in message, message
  } else {
    test.fail(f"expected a refusal: {expected}")
  }
}

test the_example_of_rfc_7677 {
  assert scram.first_message(NONCE, user: "user") == "n,,n=user,r=rOprNGfwEbeRWgbNEkqO"
  let proof = scram.prove("pencil", NONCE, CHALLENGE, user: "user")?
  assert proof.message == "c=biws,r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,p=dHzbZapWIk4jUhN+Ute9ytag9zjfMHgsqmmiz7AndVQ="
  scram.check("v=6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4=", proof)
}

test a_server_has_to_prove_itself {
  let proof = scram.prove("pencil", NONCE, CHALLENGE, user: "user")?
  refused(scram.check("v=6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G5=", proof), "did not prove")
  refused(scram.check("v=", proof), "did not prove")
  refused(scram.check("e=invalid-proof", proof), "invalid-proof")
  refused(scram.check("", proof), "no v=")
}

test a_challenge_that_cannot_be_trusted_is_refused {
  for case in [
    {
      text: "r=other%x,s=W22Z,i=4096",
      reason: "another login",
    },
    {
      text: f"r={NONCE},s=W22Z,i=4096",
      reason: "another login",
    },
    {
      text: f"m=x,r={NONCE}y,s=W22Z,i=4096",
      reason: "no r=",
    },
    {
      text: f"r={NONCE}y,s=,i=4096",
      reason: "salt",
    },
    {
      text: f"r={NONCE}y,s=*,i=4096",
      reason: "salt",
    },
    {
      text: f"r={NONCE}y,s=W22Z",
      reason: "incomplete",
    },
    {
      text: f"r={NONCE}y,s=W22Z,i=0",
      reason: "count is not valid",
    },
    {
      text: f"r={NONCE}y,s=W22Z,i=-1",
      reason: "count is not valid",
    },
    {
      text: f"r={NONCE}y,s=W22Z,i=x",
      reason: "count is not valid",
    },
    {
      text: f"r={NONCE}y,s=W22Z,i=600001",
      reason: "asks for 600001 SCRAM iterations, and this client does at most 600000",
    },
    {
      text: f"r={NONCE}y,s=W22Z,i=99999999999999999999999",
      reason: "at most 600000",
    },
  ] {
    refused(scram.prove("pencil", NONCE, case.text), case.reason)
  }
}

test a_password_that_needs_saslprep_is_refused {
  for password in ["", "naïve", "a\u{a0}b", "tab\t"] {
    assert scram.prove(password, NONCE, CHALLENGE) is Err(_), password
  }
}

test a_user_name_is_quoted {
  assert scram.first_message("x", user: "a=b,c") == "n,,n=a=3Db=2Cc,r=x"
}
