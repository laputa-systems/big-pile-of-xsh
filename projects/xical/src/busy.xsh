##! Busy time: when the events of a calendar take up time, for VFREEBUSY.

use calendar
use content
use occurrences
use timezone

## UTC seconds from `start` up to but not including `end`.
export type Period = {start: Int, end: Int}

## Periods in order that neither overlap nor touch. A tentative one may lie inside a busy one.
export type Busy = {busy: List[Period], tentative: List[Period]}

pure word(event: calendar.Component, name: Str) -> Result[Str, occurrences.OccurrenceError] {
  match calendar.property(event, name) {
    Ok(found) => Ok(if found == null { "" } else { found.value.upper() })
    Err(error) => Err(.Event("", .Property(error)))
  }
}

pure joined(periods: List[Period]) -> List[Period] {
  var found: List[Period] = []
  for period in periods {
    let last = found.len() - 1
    if last >= 0 and period.start <= found[last].end {
      found[last] = {...found[last], end: period.end} when period.end > found[last].end
    } else {
      found += [period]
    }
  }

  found
}

## The busy time from `from` up to but not including `to`, cut at both. Events that are
## transparent, cancelled or without a length take none, and those with STATUS:TENTATIVE
## count apart. Dates and floating times count as UTC, as in `occurrences.expand`.
export pure find(source: calendar.Calendar, from: Int, to: Int) -> Result[Busy, occurrences.OccurrenceError] {
  var sure: List[Period] = []
  var unsure: List[Period] = []
  for one in occurrences.expand(source, from, to, limit: occurrences.MAX_LIMIT)? {
    let event = source.components[one.component]
    continue when one.end <= one.start or word(event, "TRANSP")? == "TRANSPARENT"

    let period = Period(
      start: if one.start < from { from } else { one.start },
      end: if one.end > to { to } else { one.end },
    )
    if word(event, "STATUS")? == "TENTATIVE" { unsure += [period] } else { sure += [period] }
  }

  Ok(Busy(busy: joined(sure), tentative: joined(unsure)))
}

pure stamp(seconds: Int) -> Str {
  let time = occurrences.wall_time({component: 0, start: seconds, end: seconds, wall: seconds})
  f"{time.year:04}{time.month:02}{time.day:02}T{time.hour:02}{time.minute:02}{time.second:02}Z"
}

pure line(name: Str, value: Str, kind = "") -> content.ParameterizedLine {
  let parameters: List[content.Parameter] = if kind == "" { [] } else { [{name: "FBTYPE", values: [kind]}] }
  content.ParameterizedLine(name:, parameters:, value:)
}

## A VFREEBUSY component for a calendar. `uid` and `made`, the time it was made in UTC
## seconds, are the caller's.
export pure component(found: Busy, uid: Str, made: Int, from: Int, to: Int) -> calendar.Component {
  let head = [
    line("UID", content.encode_text(uid) ?? ""),
    line("DTSTAMP", stamp(made)),
    line("DTSTART", stamp(from)),
    line("DTEND", stamp(to)),
  ]
  let busy = [line("FREEBUSY", f"{stamp(one.start)}/{stamp(one.end)}", kind: "BUSY") for one in found.busy]
  let tentative = [
    line("FREEBUSY", f"{stamp(one.start)}/{stamp(one.end)}", kind: "BUSY-TENTATIVE") for one in found.tentative
  ]
  calendar.Component(name: "VFREEBUSY", depth: 1, properties: head + busy + tentative)
}
