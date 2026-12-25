##! COPY between a PostgreSQL server and this client, a piece at a time.
##!
##! `open_out` and `open_in` start a COPY. Until `read` has returned its last piece, or
##! `finish`, `abort` or `stop` has returned, the connection belongs to the COPY and
##! takes no other request. Data passes through as it is, in the format that the statement
##! names. No more than one piece is held, whatever the size of the table.
##!
##! After an error the connection is in step with the server or closed, as in `pg.exchange`.

use src.pg

## Bytes that `read` collects before it returns a piece. One row may exceed it.
export const PIECE = 65536

# Bytes of data in one CopyData message.
const FRAME = 65536

## A COPY that is under way. `binary` is the format of the data and `columns` the number
## of its columns, both as the server reports them.
export type Copy = {conn: pg.PgConn, binary: Bool, columns: Int}

## A piece of the data that the server sends. The last one has the command tag.
export type Piece = {copy: Copy, data: Bytes, tag: Str?}

## The end of a COPY.
export type Copied = {conn: pg.PgConn, tag: Str}

# One message that is neither a notice nor a setting. `failure` is an error of the
# statement, after which the server goes on to ReadyForQuery.
type Seen = {conn: pg.PgConn, msg: pg.WireMessage, failure: pg.PgError?}

# An Err from here means that the connection is closed.
proc next(conn: pg.PgConn) -> Result[Seen, pg.PgError] {
  advance(conn) ?? { |lost| return Err(ended(conn, lost)) }
}

proc ended(conn: pg.PgConn, lost: pg.PgError) -> pg.PgError {
  let _ = conn.sock.close()
  if let pg.PgError.Protocol {message} = lost { return pg.PgError.Closed(f"connection closed: {message}") }

  lost
}

proc advance(conn: pg.PgConn) -> Result[Seen, pg.PgError] {
  var working = conn
  loop {
    let msg = pg.read_message(working)?
    if let heard = pg.heard(working, msg)? {
      working = heard
      continue
    }

    if msg.kind == "Z" { working.transaction_status = pg.status_char(msg.body)? }
    return Ok(Seen(conn: working, msg:, failure: null)) unless msg.kind == "E"

    let error = pg.parse_error_response(msg.body)?
    if let pg.PgError.Server {severity, ..} = error { return Err(error) when severity in ["FATAL", "PANIC"] }
    return Ok(Seen(conn: working, msg:, failure: error))
  }
}

proc send(conn: pg.PgConn, data: Bytes) -> Result[Unit, pg.PgError] {
  if let Err(lost) = pg.send_all(conn, data) { return Err(ended(conn, lost)) }
}

# Reads to ReadyForQuery. The first error counts, and data on the way is dropped.
proc settle(conn: pg.PgConn, failure: pg.PgError? = null, tag = "") -> Result[Copied, pg.PgError] {
  var working = conn
  var found = failure
  var last = tag
  loop {
    let seen = next(working)?
    working = seen.conn
    if found == null { found = seen.failure }
    match seen.msg.kind {
      "C" => {
        if last != "" { found = found ?? pg.PgError.Protocol("COPY has to be the only statement") }
        last = pg.cstr_at(seen.msg.body, 0)?.value
      }
      # A second COPY FROM STDIN waits for data.
      "G" => send(working, pg.framed_message("f", b"COPY has to be the only statement\0")?)
      "Z" => {
        if let error = found { return Err(error) }
        return Ok(Copied(conn: working, tag: last))
      }
      else => {}
    }
  }
}

proc start(conn: pg.PgConn, sql: Str, wanted: Str, other: Str) -> Result[Copy, pg.PgError] {
  fail .Closed("connection is closed") when conn.closed
  fail .Protocol("NUL in query text") when "\0" in sql

  let fresh: pg.PgConn = {...conn, notices: [], notifications: []}
  send(fresh, pg.query_message(sql)?)
  let seen = next(fresh)?
  if seen.msg.kind == wanted {
    let columns = pg.be16_at(seen.msg.body, 1) ?? { |lost| return Err(ended(conn, lost)) }
    return Ok(Copy(conn: seen.conn, binary: seen.msg.body.byte_at(0) == 1, columns:))
  }

  if seen.msg.kind == other and other == "G" {
    send(seen.conn, pg.framed_message("f", b"the client does not send data\0")?)
  }
  let failure = seen.failure ?? pg.PgError.Protocol(
    f"the statement is no COPY {if wanted == "H" { "TO STDOUT" } else { "FROM STDIN" }}",
  )
  fail .Protocol("the query is empty") when seen.msg.kind == "Z"
  let _ = settle(seen.conn, failure:)?
  Err(failure)
}

## Starts a `COPY ... TO STDOUT`. Any other statement is refused, but the server has
## then already run it.
export proc open_out(conn: pg.PgConn, sql: Str) -> Result[Copy, pg.PgError] {
  start(conn, sql, "H", "G")
}

## The next piece of the data. It ends at the end of a row, except in binary format,
## where the header and the trailer are pieces of rows of their own. A failure of the
## server comes as an Err, after which the pieces before it are no whole result.
export proc read(copy: Copy) -> Result[Piece, pg.PgError] {
  var conn = copy.conn
  var size = 0
  var tag = null
  let parts: List[Bytes] = collect {
    while size < PIECE {
      let seen = next(conn)?
      conn = seen.conn
      if let error = seen.failure {
        let _ = settle(conn, failure: error)?
        return Err(error)
      }

      match seen.msg.kind {
        "d" => {
          yield seen.msg.body
          size += seen.msg.body.len()
        }
        "c" => {
          let done = settle(conn)?
          conn = done.conn
          tag = done.tag
          break
        }
        else => return Err(ended(conn, pg.PgError.Protocol(f"unexpected message {seen.msg.kind} during COPY")))
      }
    }
  }
  Ok(Piece(copy: {...copy, conn: conn}, data: bytes.concat(parts), tag:))
}

## Stops a COPY to this client before its end. The server is asked to cancel it, and what
## it had already sent is read and dropped. Inside a transaction that leaves it failed.
export proc stop(copy: Copy) -> Result[pg.PgConn, pg.PgError] {
  if let Err(lost) = pg.cancel(pg.cancel_key(copy.conn)) { return Err(ended(copy.conn, lost)) }
  match settle(copy.conn) {
    Ok(done) => Ok(done.conn)
    Err(pg.PgError.Server {code: "57014", ..}) => Ok(pg.query(copy.conn, "")?.conn)
    Err(error) => Err(error)
  }
}

## Starts a `COPY ... FROM STDIN`. Any other statement is refused, but the server has
## then already run it.
export proc open_in(conn: pg.PgConn, sql: Str) -> Result[Copy, pg.PgError] {
  start(conn, sql, "G", "H")
}

## Sends data. It may end anywhere, also inside a row. The server reports bad data only
## at `finish`.
export proc write(copy: Copy, data: Bytes) -> Result[Unit, pg.PgError] {
  for i in range((data.len() + FRAME - 1) / FRAME) {
    let at = i * FRAME
    let end = if at + FRAME < data.len() { at + FRAME } else { data.len() }
    send(copy.conn, pg.framed_message("d", data[at..end])?)
  }
}

## Ends the data. Ok means that the server has taken all rows.
export proc finish(copy: Copy) -> Result[Copied, pg.PgError] {
  send(copy.conn, pg.framed_message("c", b"")?)
  settle(copy.conn)
}

## Gives up a COPY to the server, which then keeps no row of it. Returns the connection, whose
## transaction has failed if one was open.
export proc abort(copy: Copy, reason: Str) -> Result[pg.PgConn, pg.PgError] {
  fail .Protocol("NUL in the reason") when "\0" in reason

  send(copy.conn, pg.framed_message("f", pg.text_bytes(reason + "\0")?)?)
  match settle(copy.conn) {
    Err(pg.PgError.Server {..}) => Ok(pg.query(copy.conn, "")?.conn)
    Ok(done) => Ok(done.conn)
    Err(error) => Err(error)
  }
}
