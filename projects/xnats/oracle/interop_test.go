package oracle

import (
 "bufio"
 "bytes"
 "fmt"
 "os/exec"
 "strings"
 "testing"
 "time"

 "github.com/nats-io/nats.go"
)

func TestOfficialClient(t *testing.T) {
 cmd := exec.Command("xsh", "../src/server.xsh", "serve", "127.0.0.1", "0")
 stdout, err := cmd.StdoutPipe()
 if err != nil { t.Fatal(err) }
 if err = cmd.Start(); err != nil { t.Fatal(err) }
 defer func() { _ = cmd.Process.Kill(); _ = cmd.Wait() }()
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
 msg, err = a.NextMsg(time.Second)
 if err != nil || !bytes.Equal(msg.Data, payload) { t.Fatalf("queue message %v, error %v", msg, err) }
 if msg, err = b.NextMsg(100*time.Millisecond); err != nats.ErrTimeout { t.Fatalf("second queue message %v, error %v", msg, err) }
}
