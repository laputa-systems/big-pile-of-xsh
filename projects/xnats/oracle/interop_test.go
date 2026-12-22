package oracle

import (
 "bufio"
 "bytes"
 "context"
 "fmt"
 "io"
 "net"
 "os/exec"
 "strings"
 "syscall"
 "testing"
 "time"

 "github.com/nats-io/nats.go"
)

func TestOfficialClient(t *testing.T) {
 ctx, cancel := context.WithTimeout(t.Context(), 20*time.Second)
 defer cancel()
 // The limit is below what checkBlockedReader publishes, so that peer has to be dropped.
 cmd := exec.CommandContext(ctx, "xsh", "../src/server.xsh", "serve", "127.0.0.1", "0", "--max-pending=4194304")
 stdout, err := cmd.StdoutPipe()
 if err != nil { t.Fatal(err) }
 if err = cmd.Start(); err != nil { t.Fatal(err) }
 defer func() {
  if err := cmd.Process.Kill(); err != nil {
   t.Errorf("stopping broker: %v", err)
  }
  err := cmd.Wait()
  exit, ok := err.(*exec.ExitError)
  if !ok || exit.Sys().(syscall.WaitStatus).Signal() != syscall.SIGKILL {
   t.Errorf("unexpected broker exit: %v", err)
  }
 }()
 line, err := bufio.NewReader(stdout).ReadString('\n')
 if err != nil { t.Fatal(err) }
 var port int
 if _, err = fmt.Sscanf(strings.TrimSpace(line), "READY %d", &port); err != nil { t.Fatal(err) }
 c, err := nats.Connect(fmt.Sprintf("nats://127.0.0.1:%d", port), nats.NoReconnect())
 if err != nil { t.Fatal(err) }
 defer c.Close()
 normal, err := c.SubscribeSync("jobs")
 if err != nil { t.Fatal(err) }
 a, err := c.QueueSubscribeSync("jobs", "workers")
 if err != nil { t.Fatal(err) }
 b, err := c.QueueSubscribeSync("jobs", "workers")
 if err != nil { t.Fatal(err) }
 if err = c.FlushTimeout(time.Second); err != nil { t.Fatal(err) }
 payload := []byte{0, 255, 1}
 if err = c.Publish("jobs", payload); err != nil { t.Fatal(err) }
 if err = c.FlushTimeout(time.Second); err != nil { t.Fatal(err) }
 msg, err := normal.NextMsg(time.Second)
 if err != nil || !bytes.Equal(msg.Data, payload) { t.Fatalf("normal message %v, error %v", msg, err) }
 pendingA, _, err := a.Pending()
 if err != nil { t.Fatal(err) }
 pendingB, _, err := b.Pending()
 if err != nil { t.Fatal(err) }
 if pendingA+pendingB != 1 { t.Fatalf("queue pending counts %d, %d", pendingA, pendingB) }
 member := a
 if pendingB == 1 { member = b }
 msg, err = member.NextMsg(time.Second)
 if err != nil || !bytes.Equal(msg.Data, payload) { t.Fatalf("queue message %v, error %v", msg, err) }

 var workers []*nats.Subscription
 for _, subject := range []string{"jobs.a", "jobs.b"} {
  for range 2 {
   sub, err := c.QueueSubscribeSync(subject, "shared")
   if err != nil { t.Fatal(err) }
   workers = append(workers, sub)
  }
 }
 tail, err := c.SubscribeSync("jobs.>")
 if err != nil { t.Fatal(err) }
 if err := c.Publish("jobs", payload); err != nil { t.Fatal(err) }
 for i := range 4 {
  for _, subject := range []string{"jobs.a", "jobs.b"} {
   if err := c.Publish(subject, []byte{byte(i)}); err != nil { t.Fatal(err) }
  }
 }
 if err := c.FlushTimeout(time.Second); err != nil { t.Fatal(err) }
 for index, sub := range workers {
  for i := range 2 {
   msg, err := sub.NextMsg(time.Second)
   if err != nil || !bytes.Equal(msg.Data, []byte{byte(2*i + index%2)}) {
    t.Fatalf("worker %d message %d: %v, error %v", index, i, msg, err)
   }
  }
  if n, _, err := sub.Pending(); err != nil || n != 0 {
   t.Fatalf("worker %d extra deliveries: %d, error %v", index, n, err)
  }
 }
 if n, _, err := tail.Pending(); err != nil || n != 8 {
  t.Fatalf("tail wildcard deliveries: %d, error %v", n, err)
 }

 responder, err := nats.Connect(c.ConnectedUrl(), nats.NoReconnect())
 if err != nil { t.Fatal(err) }
 defer responder.Close()
 if _, err = responder.Subscribe("echo", func(req *nats.Msg) {
  if err := req.Respond(req.Data); err != nil { t.Error(err) }
 }); err != nil { t.Fatal(err) }
 if err = responder.FlushTimeout(time.Second); err != nil { t.Fatal(err) }
 reply, err := c.Request("echo", payload, 2*time.Second)
 if err != nil || !bytes.Equal(reply.Data, payload) { t.Fatalf("reply %v, error %v", reply, err) }

 checkAutoUnsubscribe(t, c)
 checkBlockedReader(t, c, port)
}

func checkAutoUnsubscribe(t *testing.T, base *nats.Conn) {
 t.Helper()
 c, err := nats.Connect(base.ConnectedUrl(), nats.NoReconnect())
 if err != nil { t.Fatal(err) }
 defer c.Close()

 publishAll := func(subject string, payloads ...string) {
  t.Helper()
  for _, payload := range payloads {
   if err := c.Publish(subject, []byte(payload)); err != nil { t.Fatal(err) }
  }
  if err := c.FlushTimeout(time.Second); err != nil { t.Fatal(err) }
 }
 expectMax := func(sub *nats.Subscription, payloads []string) {
  t.Helper()
  for _, want := range payloads {
   msg, err := sub.NextMsg(time.Second)
   if err != nil || string(msg.Data) != want {
    t.Fatalf("bounded delivery %q: got %v, error %v", want, msg, err)
   }
  }
  if _, err := sub.NextMsg(50 * time.Millisecond); err != nats.ErrMaxMessages {
   t.Fatalf("expected ErrMaxMessages after limit, got %v", err)
  }
 }

 sub, err := c.SubscribeSync("bounded.max")
 if err != nil { t.Fatal(err) }
 if err := sub.AutoUnsubscribe(3); err != nil { t.Fatal(err) }
 if err := c.FlushTimeout(time.Second); err != nil { t.Fatal(err) }
 before := c.Stats().InMsgs
 publishAll("bounded.max", "0", "1", "2", "3", "4")
 expectMax(sub, []string{"0", "1", "2"})
 if got := c.Stats().InMsgs - before; got != 3 {
  t.Fatalf("fresh AutoUnsubscribe frame count %d, want 3", got)
 }

 sub, err = c.SubscribeSync("bounded.after")
 if err != nil { t.Fatal(err) }
 if err := c.FlushTimeout(time.Second); err != nil { t.Fatal(err) }
 before = c.Stats().InMsgs
 publishAll("bounded.after", "first")
 msg, err := sub.NextMsg(time.Second)
 if err != nil || string(msg.Data) != "first" { t.Fatalf("first bounded delivery %v, error %v", msg, err) }
 if err := sub.AutoUnsubscribe(3); err != nil { t.Fatal(err) }
 if err := c.FlushTimeout(time.Second); err != nil { t.Fatal(err) }
 publishAll("bounded.after", "a", "b", "c", "d")
 expectMax(sub, []string{"a", "b"})
 if got := c.Stats().InMsgs - before; got != 3 {
  t.Fatalf("already-delivered AutoUnsubscribe frame count %d, want 3", got)
 }

 sub, err = c.SubscribeSync("bounded.repeat")
 if err != nil { t.Fatal(err) }
 if err := c.FlushTimeout(time.Second); err != nil { t.Fatal(err) }
 before = c.Stats().InMsgs
 publishAll("bounded.repeat", "first")
 msg, err = sub.NextMsg(time.Second)
 if err != nil || string(msg.Data) != "first" { t.Fatalf("repeat first delivery %v, error %v", msg, err) }
 if err := sub.AutoUnsubscribe(5); err != nil { t.Fatal(err) }
 if err := sub.AutoUnsubscribe(3); err != nil { t.Fatal(err) }
 if err := c.FlushTimeout(time.Second); err != nil { t.Fatal(err) }
 publishAll("bounded.repeat", "a", "b", "c", "d")
 expectMax(sub, []string{"a", "b"})
 if got := c.Stats().InMsgs - before; got != 3 {
  t.Fatalf("repeated AutoUnsubscribe frame count %d, want 3", got)
 }

 sub, err = c.SubscribeSync("bounded.below")
 if err != nil { t.Fatal(err) }
 if err := c.FlushTimeout(time.Second); err != nil { t.Fatal(err) }
 publishAll("bounded.below", "0", "1")
 for _, want := range []string{"0", "1"} {
  msg, err = sub.NextMsg(time.Second)
  if err != nil || string(msg.Data) != want {
   t.Fatalf("below-limit delivery %q: got %v, error %v", want, msg, err)
  }
 }
 if err := sub.AutoUnsubscribe(1); err != nil { t.Fatal(err) }
 if err := c.FlushTimeout(time.Second); err != nil { t.Fatal(err) }
 before = c.Stats().InMsgs
 publishAll("bounded.below", "2", "3")
 if got := c.Stats().InMsgs - before; got != 0 {
  t.Fatalf("frames after unsubscribe below delivered count %d, want 0", got)
 }

 qa, err := c.QueueSubscribeSync("bounded.queue", "workers")
 if err != nil { t.Fatal(err) }
 qb, err := c.QueueSubscribeSync("bounded.queue", "workers")
 if err != nil { t.Fatal(err) }
 if err := c.FlushTimeout(time.Second); err != nil { t.Fatal(err) }
 if err := qa.AutoUnsubscribe(1); err != nil { t.Fatal(err) }
 if err := qb.AutoUnsubscribe(1); err != nil { t.Fatal(err) }
 if err := c.FlushTimeout(time.Second); err != nil { t.Fatal(err) }
 before = c.Stats().InMsgs
 publishAll("bounded.queue", "q0", "q1")
 qaMsg, err := qa.NextMsg(time.Second)
 if err != nil { t.Fatalf("queue bounded delivery: %v", err) }
 qbMsg, err := qb.NextMsg(time.Second)
 if err != nil { t.Fatalf("queue bounded delivery: %v", err) }
 if bytes.Equal(qaMsg.Data, qbMsg.Data) {
  t.Fatalf("queue members received duplicate payload %q", qaMsg.Data)
 }
 if _, err := qa.NextMsg(50 * time.Millisecond); err != nats.ErrMaxMessages {
  t.Fatalf("queue member a expected ErrMaxMessages, got %v", err)
 }
 if _, err := qb.NextMsg(50 * time.Millisecond); err != nats.ErrMaxMessages {
  t.Fatalf("queue member b expected ErrMaxMessages, got %v", err)
 }
 if got := c.Stats().InMsgs - before; got != 2 {
  t.Fatalf("queue bounded frame count %d, want 2", got)
 }
 before = c.Stats().InMsgs
 publishAll("bounded.queue", "q2", "q3")
 if got := c.Stats().InMsgs - before; got != 0 {
  t.Fatalf("queue frames after limits %d, want 0", got)
 }
}

func checkBlockedReader(t *testing.T, c *nats.Conn, port int) {
 t.Helper()
 slow, err := net.DialTimeout("tcp", fmt.Sprintf("127.0.0.1:%d", port), time.Second)
 if err != nil { t.Fatal(err) }
 defer slow.Close()
 // Small enough to stall the broker within 96 messages, and larger than a loopback segment:
 // below that, Linux trickles out the bytes queued before the disconnect for many seconds.
 if err := slow.(*net.TCPConn).SetReadBuffer(256*1024); err != nil { t.Fatal(err) }
 if err := slow.SetDeadline(time.Now().Add(12*time.Second)); err != nil { t.Fatal(err) }
 reader := bufio.NewReader(slow)
 if line, err := reader.ReadString('\n'); err != nil || !strings.HasPrefix(line, "INFO ") {
  t.Fatalf("unexpected greeting %q: %v", line, err)
 }
 if _, err := io.WriteString(slow, "CONNECT {\"verbose\":false}\r\nSUB bulk 1\r\nPING\r\n"); err != nil { t.Fatal(err) }
 if line, err := reader.ReadString('\n'); err != nil || line != "PONG\r\n" {
  t.Fatalf("subscription barrier %q: %v", line, err)
 }
 healthy, err := c.SubscribeSync("bulk")
 if err != nil { t.Fatal(err) }
 data := bytes.Repeat([]byte{42}, 128*1024)
 for i := range 96 {
  data[0] = byte(i)
  if err := c.Publish("bulk", data); err != nil { t.Fatal(err) }
  if err := c.FlushTimeout(4*time.Second); err != nil { t.Fatal(err) }
  msg, err := healthy.NextMsg(time.Second)
  if err != nil || !bytes.Equal(msg.Data, data) {
   t.Fatalf("healthy client delivery %d: %v", i, err)
  }
 }
 if err := slow.SetReadDeadline(time.Now().Add(4*time.Second)); err != nil { t.Fatal(err) }
 n, err := io.Copy(io.Discard, reader)
 if err != nil || n == 0 || n >= int64(len(data)*96) {
  t.Fatalf("expected partial stream and disconnect, got %d bytes and %v", n, err)
 }
}
