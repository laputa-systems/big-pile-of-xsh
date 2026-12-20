package oracle

import (
 "bufio"
 "bytes"
 "context"
 "fmt"
 "os/exec"
 "strings"
 "syscall"
 "testing"
 "time"

 "github.com/nats-io/nats.go"
)

func TestOfficialClient(t *testing.T) {
 ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
 defer cancel()
 cmd := exec.CommandContext(ctx, "xsh", "../src/server.xsh", "serve", "127.0.0.1", "0")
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

 responder, err := nats.Connect(c.ConnectedUrl(), nats.NoReconnect())
 if err != nil { t.Fatal(err) }
 defer responder.Close()
 if _, err = responder.Subscribe("echo", func(req *nats.Msg) {
  if err := req.Respond(req.Data); err != nil { t.Error(err) }
 }); err != nil { t.Fatal(err) }
 if err = responder.FlushTimeout(time.Second); err != nil { t.Fatal(err) }
 reply, err := c.Request("echo", payload, 2*time.Second)
 if err != nil || !bytes.Equal(reply.Data, payload) { t.Fatalf("reply %v, error %v", reply, err) }
}
