##! Cancel a request of another process.
##!
##! Usage: xsh tests/cancel_sleep.xsh PORT PID KEY
##! Waits until the server says that the process PID runs pg_sleep, and then
##! cancels it with the backend key.

use src.pg

proc main(...argv: List[Str]) {
  let target = pg.CancelKey(host: "127.0.0.1", port: argv[0] as Int, pid: argv[1] as Int, key: argv[2] as Int)
  let watch = pg.connect(target.host, target.port, "xpg", "postgres")?
  let sleeping = f"SELECT 1 FROM pg_stat_activity WHERE pid = {target.pid} AND wait_event = 'PgSleep'"
  while pg.query(watch, sleeping)?.result.rows.is_empty() { time.sleep(10ms) }

  let _ = pg.close(watch)?
  pg.cancel(target)
}
