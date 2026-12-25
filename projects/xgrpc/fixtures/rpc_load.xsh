##! Makes COUNT unary calls one after another to the echo service on PORT, and prints the
##! median and the 99th percentile of their times in microseconds.

use net
use xgrpc.rpc

cli main(port: Int, count: Int) [net, time, error, io] {
  let conn = net.connect("127.0.0.1", port, timeout: 5s)?.http2_client()?
  let payload = b"x".repeat(100)?
  let times = collect {
    for _ in range(count) {
      let begun = time.monotonic()?
      assert rpc.call(conn, "localhost", "/echo.Echo/Unary", [payload])?.messages == [payload]
      yield time.monotonic()? - begun
    }
  } |> sort
  print f"{times[count / 2] / 1000} {times[count * 99 / 100] / 1000}"
}
