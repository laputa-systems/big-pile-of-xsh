##! Build events over a broker. `report` publishes one event for each line of stdin, and
##! `follow` prints them as they come and a total for each repository at the end.
##! An event is {"repo":"xsh","job":"test","state":"passed","seconds":41} and travels on the
##! subject `builds.REPO.STATE`, so a follower can ask for one repository or only for failures.
use session

type Event = {repo: Str, job: Str, state: Str, seconds: Int}
type Total = {events: Int, failed: Int, seconds: Int}

const FINISHED = "builds-finished"

## Publish the events on stdin, then the end of the run when `finish` is set.
cli main report(host: Str, port: Int, finish = false) [net, env, time, error, io] {
  var link = session.open(host, port, session.Rules())?
  let input = io.stdin_text()?
  for line in input.split("\n") {
    continue when line.trim() == ""
    let event = json.decode(line)?.require(Event)?
    link = session.publish(link, f"builds.{event.repo}.{event.state}", bytes.from_text(json.encode(event)?))?
  }

  link = session.publish(link, FINISHED, b"")? when finish
  fail "the broker did not take every event" unless session.close(link, 5000)?.ok
}

## Print the events of a filter until a reporter finishes or none comes for `idle` seconds.
cli main follow(host: Str, port: Int, filter = "builds.>", idle = 60) [net, env, time, error, io] {
  var link = session.subscribe(session.open(host, port, session.Rules())?, filter)?
  link = session.subscribe(link, FINISHED)?
  let ready = session.flush(link, 5000)?
  fail "the broker did not answer" unless ready.ok
  link = ready.session
  print "following"
  io.flush_stdout()
  var totals: Map[Total] = {}
  while true {
    let next = session.next_message(link, idle * 1000)?
    link = next.session
    guard let message = next.message else { break }
    break when message.subject == FINISHED
    let event = json.decode(message.payload as Str)?.require(Event)?
    print f"{event.repo} {event.job} {event.state} {event.seconds}s"
    io.flush_stdout()
    let before = totals.get(event.repo) ?? Total(events: 0, failed: 0, seconds: 0)
    totals[event.repo] = Total(
      events: before.events + 1,
      failed: before.failed + (if event.state == "failed" { 1 } else { 0 }),
      seconds: before.seconds + event.seconds,
    )
  }

  for repo in totals.keys() |> sort {
    let total = totals[repo]
    print f"total {repo}: {total.events} events, {total.failed} failed, {total.seconds}s"
  }

  let _ = session.close(link, 1000)?
}
