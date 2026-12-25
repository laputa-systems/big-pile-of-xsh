##! The build-event example with a broker, two followers and two reporters.
proc started(arguments: List[Str]) -> Result[ProcessHandle] {
  let xsh = process.which("xsh")?
  Ok(process.spawn_duplex(process.command_argv(xsh, [f"{xsh}", @arguments]), lifetime: 60s)?)
}

proc line(handle: ProcessHandle) -> Result[Str] {
  Ok((handle.read_stdout_line(1000, timeout: 20s)? ?? b"").utf8()?.trim())
}

test followers_see_the_events_they_ask_for { |ctx|
  let example = f"{ctx.core_dir / p"examples/builds.xsh"}"
  let broker = started([f"{ctx.core_dir / p"src/server.xsh"}", "serve", "127.0.0.1", "0"])?
  let port = line(broker)?.split(" ")[1]
  let all = started([example, "follow", "127.0.0.1", port])?
  let failures = started([example, "follow", "127.0.0.1", port, "--filter", "builds.*.failed"])?
  assert line(all)? == "following"
  assert line(failures)? == "following"
  let first = started([example, "report", "127.0.0.1", port])?
  let _ = first.write_stdin(b"{\"repo\":\"xsh\",\"job\":\"test\",\"state\":\"passed\",\"seconds\":41}\n")?
  first.close_stdin()
  assert line(all)? == "xsh test passed 41s"
  let second = started([example, "report", "127.0.0.1", port, "--finish"])?
  let events = [
    "{\"repo\":\"stuff\",\"job\":\"lint\",\"state\":\"failed\",\"seconds\":3}",
    "{\"repo\":\"xsh\",\"job\":\"lint é\",\"state\":\"failed\",\"seconds\":9}",
  ]
  let _ = second.write_stdin(bytes.from_text(events.join("\n")))?
  second.close_stdin()
  assert line(all)? == "stuff lint failed 3s"
  assert line(all)? == "xsh lint é failed 9s"
  assert line(all)? == "total stuff: 1 events, 1 failed, 3s"
  assert line(all)? == "total xsh: 2 events, 1 failed, 50s"
  assert line(failures)? == "stuff lint failed 3s"
  assert line(failures)? == "xsh lint é failed 9s"
  let _ = broker.cancel()
}
